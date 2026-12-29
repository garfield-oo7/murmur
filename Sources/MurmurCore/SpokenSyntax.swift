import Foundation

/// Tidies paths and slash commands the recognizer half-gets right. It already turns
/// spoken "slash" and "dot" into "/" and ".", but glues commands onto the previous word
/// ("Run/model"), mishears "tilde" ("Tilda/", "Hilda/") and capitalizes path parts
/// ("~/.Claude/settings.Jason").
public enum SpokenSyntax {
    /// Slash commands of Claude Code, Codex and similar CLIs.
    public static let slashCommands: Set<String> = [
        "advisor", "model", "compact", "clear", "init", "help", "review", "config", "cost", "memory", "permissions",
        "resume", "agents", "mcp", "hooks", "login", "logout", "status", "doctor", "export", "context",
        "rewind", "plugin", "plugins", "skills", "add-dir", "terminal-setup", "statusline", "usage", "ide",
        "security-review", "vim", "approvals", "diff", "fast", "loop", "output-style", "upgrade", "bug",
        "pr-comments", "install-github-app", "new", "mention", "quit", "exit", "plan", "todos", "tasks",
        "swarm", "sharpen", "poteto", "council", "ultracode",
    ]

    /// How the recognizer tends to write "tilde" right before a slash.
    private static let tildeWords: Set<String> = ["tilde", "tilda", "tilder", "hilda", "tilled", "tilly"]

    /// Path parts that should be lowercase, with mishearings ("Jason" for json).
    private static let pathParts: [String: String] = [
        "claude": "claude", "codex": "codex", "cursor": "cursor", "config": "config", "ssh": "ssh",
        "git": "git", "github": "github", "vscode": "vscode", "local": "local", "cache": "cache",
        "json": "json", "jason": "json", "jsonl": "jsonl", "md": "md", "yaml": "yaml", "yml": "yml",
        "toml": "toml", "txt": "txt", "env": "env", "sh": "sh", "zsh": "zsh", "zshrc": "zshrc",
        "bashrc": "bashrc", "swift": "swift", "py": "py", "ts": "ts", "tsx": "tsx", "js": "js",
        "plist": "plist", "lock": "lock", "log": "log", "xcconfig": "xcconfig", "mcp": "mcp",
    ]

    private static let spokenCommand = try! NSRegularExpression(
        pattern: #"(?i)\bslash[ \t]+("# + slashCommands.sorted().joined(separator: "|") + #")(?![\w/-])"#
    )
    private static let openGitHub = try! NSRegularExpression(pattern: #"(?i)\b(open|visit) get up\b"#)
    private static let waveformPosition = try! NSRegularExpression(
        pattern: #"(?i)\bwheel form(?= (?:is |was )?(?:still )?on the (?:left|right)[ -](?:hand[ -])?side\b)"#
    )
    private static let compressedCSV = try! NSRegularExpression(
        pattern: #"(?i)(?<!\S)([\w~./-]+(?:[ \t]+underscore[ \t]+[\w-]+)*)[ \t]+dot[ \t]+c[ \t]*s[ \t]*v[ \t]+dot[ \t]+g[ \t]*z\b"#
    )
    // Only join spoken separators inside a known hidden settings directory.
    private static let settingsPath = try! NSRegularExpression(
        pattern: #"(?i)(?<!\S)(?:~|tilde|tilda|tinder)\s*(?:/|slash\s+)\s*(?:\.|dot\s+)(claude|cloth?|codex|cursor|config)\s*(?:/|slash\s+)\s*([\w-]+)\s*(?:\.|dot\s+)(json|jason|jsonl|toml|yaml|yml|md)\b"#
    )

    public static func apply(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        var formatted = spokenCommand.stringByReplacingMatches(in: text, range: range, withTemplate: "/$1")
        formatted = openGitHub.stringByReplacingMatches(in: formatted, range: NSRange(formatted.startIndex..., in: formatted),
                                                        withTemplate: "$1 GitHub")
        formatted = waveformPosition.stringByReplacingMatches(in: formatted, range: NSRange(formatted.startIndex..., in: formatted),
                                                              withTemplate: "waveform")
        let paths = formatted
        for match in settingsPath.matches(in: paths, range: NSRange(paths.startIndex..., in: paths)).reversed() {
            guard let folder = Range(match.range(at: 1), in: paths), let name = Range(match.range(at: 2), in: paths),
                  let ext = Range(match.range(at: 3), in: paths), let full = Range(match.range, in: formatted) else { continue }
            let directory = paths[folder].lowercased()
            let normalized = directory == "cloth" || directory == "clot" ? "claude" : directory
            formatted.replaceSubrange(full, with: "~/.\(normalized)/\(paths[name]).\(paths[ext])")
        }
        // A slash or underscore identifies an existing path. A plain basename needs
        // an explicit file cue, so spelling out letters in prose stays untouched.
        let input = formatted
        for match in compressedCSV.matches(in: input, range: NSRange(input.startIndex..., in: input)).reversed() {
            guard let nameRange = Range(match.range(at: 1), in: input),
                  let fullRange = Range(match.range, in: formatted) else { continue }
            let name = String(input[nameRange])
            let anchored = name.contains("/") || name.contains("_") || name.contains(" ")
                || name.hasPrefix(".") || input[..<nameRange.lowerBound].range(
                    of: #"(?i)\b(?:file|filename|save as|save that as|save it as)[ \t]+$"#, options: .regularExpression
                ) != nil
            if anchored {
                let basename = name.replacingOccurrences(of: #"(?i)[ \t]+underscore[ \t]+"#,
                                                          with: "_", options: .regularExpression)
                formatted.replaceSubrange(fullRange, with: basename + ".csv.gz")
            }
        }
        var output = ""
        var word = ""
        for ch in formatted {
            if ch.isWhitespace {
                output += fixWord(word) + String(ch)
                word = ""
            } else {
                word.append(ch)
            }
        }
        return output + fixWord(word)
    }

    private static func fixWord(_ word: String) -> String {
        guard word.contains("/") else { return word }
        var w = word
        // "Tilda/projects" → "~/projects"
        if let slash = w.firstIndex(of: "/"), tildeWords.contains(w[..<slash].lowercased()) {
            w = "~" + w[slash...]
        }
        // "Run/model" → "Run /model" (also "then/clear,"), only for known commands.
        let parts = w.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2, let first = parts[0].first, first.isLetter,
           parts[0].allSatisfy(\.isLetter) {
            let (command, tail) = splitTrailingPunctuation(String(parts[1]))
            if slashCommands.contains(command.lowercased()) {
                return parts[0] + " /" + command.lowercased() + tail
            }
        }
        // "/Model" → "/model"
        if w.hasPrefix("/"), !w.dropFirst().contains("/") {
            let (command, tail) = splitTrailingPunctuation(String(w.dropFirst()))
            if slashCommands.contains(command.lowercased()) { return "/" + command.lowercased() + tail }
        }
        // Paths: "~/.Claude/settings.Jason" → "~/.claude/settings.json"
        if w.hasPrefix("~/") || w.hasPrefix("./") || w.hasPrefix("/") {
            let (path, tail) = splitTrailingPunctuation(w)
            return fixPath(path) + tail
        }
        return w
    }

    /// "clear," → ("clear", ","); "settings.json." → ("settings.json", ".")
    private static func splitTrailingPunctuation(_ s: String) -> (String, String) {
        var body = s
        var tail = ""
        while let last = body.last, ",.;:!?)\"'”’".contains(last) {
            tail.insert(last, at: tail.startIndex)
            body.removeLast()
        }
        return (body, tail)
    }

    private static func fixPath(_ path: String) -> String {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false).map { segment -> String in
            let parts = segment.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            return parts.enumerated().map { index, part in
                // The name before the first dot keeps its case (~/Library, README); dot
                // folders and extensions are mapped/lowercased when known.
                guard index > 0 else { return part }
                return pathParts[part.lowercased()] ?? part
            }.joined(separator: ".")
        }
        return segments.joined(separator: "/")
    }

}
