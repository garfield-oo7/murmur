import Foundation

/// Local presentation choices. The destination is identified only by its app ID.
public enum DictationWriting {
    public enum Destination: String, CaseIterable, Sendable {
        case mail, work, personal, other

        public static func forApp(_ bundleID: String?) -> Self? {
            switch bundleID?.lowercased() {
            case "com.apple.mail", "com.microsoft.outlook", "com.readdle.smartemail-macos", "com.superhuman.electron": .mail
            case "com.tinyspeck.slackmacgap", "com.microsoft.teams2", "com.microsoft.teams": .work
            case "com.apple.ichat", "net.whatsapp.whatsapp", "org.whispersystems.signal-desktop", "ru.keepcoder.telegram",
                 "com.hnc.discord": .personal
            case "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.warp-stable",
                 "com.apple.dt.xcode", "com.microsoft.vscode", "com.todesktop.230313mzl4w4u92": nil
            case let id? where id.hasPrefix("com.t3tools.") || id.hasPrefix("com.jetbrains."): nil
            default: .other
            }
        }
    }

    public enum Style: String, CaseIterable, Sendable {
        case natural, formal, compact, veryCasual, excited, structured
    }

    private static let filler = try! NSRegularExpression(pattern: #"(?<!\S)(?:[Uu]m+|[Uu]h+),?[ \t]+(?=\p{L})"#)
    private static let repeated = try! NSRegularExpression(
        pattern: #"(?i)(?<!\S)(I|we|you|the|a|and|to|my|our|please),?[ \t]+\1(?=[ \t])"#
    )
    private static let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"]
    private static let listMarker = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[.;] +)(\#(ordinals.joined(separator: "|"))), +"#
    )

    public static func format(_ text: String, style: Style, removeFillers: Bool, allowLineBreaks: Bool,
                              protectedWords: Set<String> = []) -> String {
        guard !text.isEmpty, !text.contains("`") else { return text }
        var result = text
        if removeFillers, text.range(of: #"[\x60"“”]|://|(?:^|\s)[~/]|(?i:\b(?:literally|spell|spelling|filler|quote|called|word)\b)"#,
                                      options: .regularExpression) == nil {
            result = filler.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
            if result != text, text.first?.isUppercase == true {
                result = capitalizingStart(result, protectedWords: protectedWords)
            }
            result = repeated.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                       withTemplate: "$1")
        }
        switch style {
        case .natural: break
        case .formal:
            result = capitalizingStart(result, protectedWords: protectedWords)
            if result.range(of: #"(?:^|\s)[\p{L}\d’'-]+$"#, options: .regularExpression) != nil { result += "." }
        case .compact:
            if result.count <= 160, result.range(of: #"(?:^|\s)\p{L}{2,}\.$"#, options: .regularExpression) != nil {
                result.removeLast()
            }
        case .veryCasual:
            result = result.components(separatedBy: " ").map { token in
                let punctuation = token.suffix(1)
                let word = ".,!?;:".contains(punctuation) ? String(token.dropLast()) : token
                guard !word.isEmpty, word.allSatisfy({ $0.isLetter || "'’".contains($0) }) else { return token }
                let keepCase = protectedWords.contains(word) || word.dropFirst().contains(where: \.isUppercase)
                let suffix = word == token || punctuation == "." ? "" : String(punctuation)
                return (keepCase ? word : word.lowercased()) + suffix
            }.joined(separator: " ")
        case .excited:
            result = result.replacingOccurrences(
                of: #"(?i)(?:^|(?<=[.!?] ))((?:thanks|thank you|great|wonderful|amazing|excellent|nice work|well done|congrats|congratulations|sounds good|looking forward to)\b[^.!?/\n]*)\.(?= |$)"#,
                with: "$1!", options: .regularExpression)
        case .structured where allowLineBreaks:
            if let list = numberedList(result) { return list }
            result = result.replacingOccurrences(of: #"^(Hi|Hello|Dear|Hey) ([\p{L}'’-]+), +(?=\p{Lu})"#,
                                                   with: "$1 $2,\n\n", options: .regularExpression)
        case .structured: break
        }
        return result
    }

    private static func capitalizingStart(_ text: String, protectedWords: Set<String>) -> String {
        guard let first = text.first, first.isLowercase else { return text }
        let word = text.prefix(while: \.isLetter)
        let separator = text.dropFirst(word.count)
        guard !word.contains(where: \.isUppercase), !protectedWords.contains(String(word)),
              separator.first.map({ !"/@_:".contains($0) }) ?? true,
              !(separator.first == "." && separator.dropFirst().first?.isLetter == true) else { return text }
        return first.uppercased() + text.dropFirst()
    }

    private static func numberedList(_ text: String) -> String? {
        let string = text as NSString
        let markers = listMarker.matches(in: text, range: NSRange(location: 0, length: string.length))
        guard (2...ordinals.count).contains(markers.count), markers[0].range.location == 0 else { return nil }
        var lines = [String]()
        for (i, marker) in markers.enumerated() {
            guard string.substring(with: marker.range(at: 1)).lowercased() == ordinals[i] else { return nil }
            let start = NSMaxRange(marker.range)
            let end = i + 1 < markers.count ? markers[i + 1].range.location : string.length
            guard end > start else { return nil }
            lines.append("\(i + 1). " + string.substring(with: NSRange(location: start, length: end - start)))
        }
        return lines.joined(separator: "\n")
    }
}
