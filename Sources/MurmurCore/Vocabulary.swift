import Foundation
import os

/// Custom vocabulary from plain-text files (format: see the header of Vocabulary.txt).
///
/// - Bundled: `Vocabulary.txt` (projects, agents, models and stack from real dictations).
/// - User: `~/Library/Application Support/Murmur/Vocabulary.txt`, same format, merged on top.
///
/// Used two ways:
/// 1. As contextual strings for DictationTranscriber, which biases recognition towards
///    the terms. (M6 test: SpeechTranscriber ignores contextual strings entirely.)
/// 2. To canonicalize the transcript: a phrase matching a term once spaces, hyphens,
///    dots and case are ignored ("tail scale", "open f1") is rewritten to the term
///    ("Tailscale", "OpenF1"), plus explicit `Term | mishearing` rules.
public struct Vocabulary: Sendable {
    public private(set) var terms: [String] = []
    /// Terms from the user's own file, which get priority where the list must be short.
    public private(set) var userTerms: [String] = []
    private var preferredHints: [String] = []

    /// User entries take priority, including terms also in the bundled list.
    /// The bundled file puts recent jargon before lower-frequency terms.
    public var contextualStrings: [String] {
        var seen: Set<String> = []
        var hints: [String] = []
        for term in userTerms + preferredHints + terms where term.count <= 64 && term.split(whereSeparator: \.isWhitespace).count <= 4 {
            if seen.insert(term.lowercased()).inserted { hints.append(term) }
            if hints.count == 100 { break }
        }
        return hints
    }
    /// Normalized spoken form → canonical term.
    private var canonical: [String: String] = [:]
    private enum Gate: Sendable {
        case always
        case technical
        case nearby(Set<String>, orTechnical: Bool)
    }

    private var corrections: [String: (term: String, gate: Gate)] = [:]
    private var markers: Set<String> = []
    private var capitalizedMarkers: Set<String> = []
    /// Longest span to try, in tokens (words and the separators between them).
    private var maxTokens = 1
    /// Multi-token terms ("Claude Opus", "Opus 5.5", "GPT-6.3"), normalized: these also mark nearby words as technical.
    private var phraseMarkers: Set<String> = []
    private var maxPhraseWords = 0
    /// Lowercased first word -> sorted descending token lengths of matching correction keys.
    private var corrFirstLengths: [String: [Int]] = [:]
    /// All non-empty normalized prefixes of keys in `canonical`.
    private var canonicalPrefixes: Set<String> = []

    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "vocabulary")

    private struct FileStamp: Equatable, Sendable {
        let path: String
        let exists: Bool
        let sec: Int
        let nsec: Int
        let size: Int64
        let ino: UInt64

        static func measure(_ url: URL) -> FileStamp {
            let path = url.path(percentEncoded: false)
            var st = stat()
            guard stat(path, &st) == 0 else {
                return FileStamp(path: path, exists: false, sec: 0, nsec: 0, size: 0, ino: 0)
            }
            return FileStamp(path: path, exists: true,
                             sec: st.st_mtimespec.tv_sec, nsec: st.st_mtimespec.tv_nsec,
                             size: Int64(st.st_size), ino: UInt64(st.st_ino))
        }
    }

    private struct CacheKey: Equatable, Sendable {
        let bundled: FileStamp?
        let user: FileStamp
    }

    private static let cache = OSAllocatedUnfairLock<(key: CacheKey, vocabulary: Vocabulary)?>(initialState: nil)

    public static let userFileURL = URL.applicationSupportDirectory
        .appending(path: "Murmur", directoryHint: .isDirectory)
        .appending(path: "Vocabulary.txt")

    /// Bundled list plus the user's file, cached by path + mtime + size + inode.
    public static func load(userFile: URL = userFileURL) -> Vocabulary {
        let bundled = Bundle.main.url(forResource: "Vocabulary", withExtension: "txt")
            ?? Bundle.module.url(forResource: "Vocabulary", withExtension: "txt")
        let key = CacheKey(bundled: bundled.map(FileStamp.measure), user: FileStamp.measure(userFile))
        if let cached = cache.withLock({ $0?.key == key ? $0?.vocabulary : nil }) {
            return cached
        }
        let vocabulary = Vocabulary(text: bundled.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "",
                                    userText: (try? String(contentsOf: userFile, encoding: .utf8)) ?? "")
        cache.withLock { $0 = (key, vocabulary) }
        log.notice("loaded \(vocabulary.terms.count) terms, \(vocabulary.corrections.count) correction rules")
        return vocabulary
    }

    public init() {}

    public init(text: String, userText: String = "") {
        add(text: text)
        add(text: userText, isUser: true)
        buildIndex()
    }

    private mutating func add(text: String, isUser: Bool = false) {
        var seen = Set(terms)
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("# Hints:") {
                let hints = line.dropFirst("# Hints:".count).split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                if isUser { userTerms += hints.filter { !$0.isEmpty } }
                else { preferredHints += hints.filter { !$0.isEmpty } }
                continue
            }
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let term = parts.first, !term.isEmpty else { continue }

            if isUser, !userTerms.contains(term) { userTerms.append(term) }
            if seen.insert(term).inserted { terms.append(term) }
            for var mishearing in parts.dropFirst() where !mishearing.isEmpty {
                let gate: Gate
                if mishearing.hasPrefix("!") {
                    mishearing.removeFirst()
                    gate = .always
                } else if let bracket = mishearing.range(of: " ["), mishearing.hasSuffix("]") {
                    let cues = mishearing[bracket.upperBound...].dropLast().lowercased().split(separator: " ")
                    mishearing = String(mishearing[..<bracket.lowerBound])
                    let orTechnical = mishearing.hasPrefix("?")
                    if orTechnical { mishearing.removeFirst() }
                    gate = .nearby(Set(cues.map(String.init)), orTechnical: orTechnical)
                } else if mishearing.hasPrefix("?") {
                    mishearing.removeFirst()
                    gate = .technical
                } else {
                    gate = mishearing.split(separator: " ").allSatisfy { Self.isDictionaryWord(String($0)) }
                        ? .technical : .always
                }
                corrections[mishearing.lowercased()] = (term, gate)
                maxTokens = max(maxTokens, Self.tokenize(mishearing).count)
            }
            // Canonicalize by spelling only when that can't capitalize ordinary prose:
            // skip single words that are plain English ("Go", "Linear", "Modal").
            let termTokens = Self.tokenize(term)
            let wordTokens = termTokens.filter(\.isWord)
            let hasTechnicalWordToken = wordTokens.contains { tok in
                !Self.isDictionaryWord(tok.text) || tok.text.contains(where: \.isNumber)
            }
            if !term.contains(" "), !Self.isDictionaryWord(term) { markers.insert(term) }
            if term.first?.isUppercase == true { capitalizedMarkers.insert(term) }
            if wordTokens.count >= 2, term.contains(" ") || hasTechnicalWordToken {
                phraseMarkers.insert(Self.normalize(term))
                maxPhraseWords = max(maxPhraseWords, wordTokens.count)
            }
            if term.contains(" ") || !Self.isDictionaryWord(term) {
                canonical[Self.normalize(term)] = term
                // Spoken forms can have extra breaks: "tail scale" for "Tailscale".
                maxTokens = max(maxTokens, termTokens.count + 4)
            }
        }
    }

    private mutating func buildIndex() {
        var lengthsByFirst: [String: Set<Int>] = [:]
        for key in corrections.keys {
            let toks = Self.tokenize(key)
            if let first = toks.first, first.isWord {
                lengthsByFirst[first.text, default: []].insert(toks.count)
            }
        }
        corrFirstLengths = lengthsByFirst.mapValues { $0.sorted(by: >) }

        var prefixes: Set<String> = []
        prefixes.reserveCapacity(canonical.count * 6)
        for norm in canonical.keys {
            var idx = norm.startIndex
            while idx < norm.endIndex {
                idx = norm.index(after: idx)
                prefixes.insert(String(norm[..<idx]))
            }
        }
        canonicalPrefixes = prefixes
    }

    // MARK: Canonicalization

    /// Formats paths and slash commands, rewrites recognized phrases to their vocabulary
    /// spelling (longest match wins), then spells out "1st" to "10th". Real-word mishearings are applied only
    /// with a matching local cue unless explicitly unconditional.
    public func canonicalize(_ text: String) -> String {
        canonicalize(text, sentenceStart: true)
    }

    func canonicalize(_ text: String, sentenceStart: Bool) -> String {
        Ordinals.spelledOut(fixTerms(text, sentenceStart: sentenceStart), sentenceStart: sentenceStart)
    }

    private func fixTerms(_ text: String, sentenceStart: Bool) -> String {
        let first = rewrite(Self.tokenize(SpokenSyntax.apply(text)), markers: nil, sentenceStart: sentenceStart)
        let tokens = Self.tokenize(first)
        let second = rewrite(tokens, markers: markerIndices(in: tokens, sentenceStart: sentenceStart), sentenceStart: sentenceStart)
        guard second != first else { return second }
        let tokens2 = Self.tokenize(second)
        return rewrite(tokens2, markers: markerIndices(in: tokens2, sentenceStart: sentenceStart), sentenceStart: sentenceStart)
    }

    private func markerIndices(in tokens: [Token], sentenceStart initialSentenceStart: Bool = true) -> Set<Int> {
        var result: Set<Int> = []
        var sentenceStart = initialSentenceStart
        for i in tokens.indices {
            let token = tokens[i]
            guard token.isWord else {
                if ".!?".contains(token.text) || token.text.contains(where: \.isNewline) { sentenceStart = true }
                continue
            }
            if markers.contains(token.text) || (!sentenceStart && capitalizedMarkers.contains(token.text))
                || (i > 0 && tokens[i - 1].text == "/")
                || (i > 1 && tokens[i - 1].text == "." && tokens[i - 2].text == "/") {
                result.insert(i)
            }
            sentenceStart = false
            var phrase = Self.normalize(token.text)
            var end = i
            for _ in 1..<max(1, maxPhraseWords) {
                guard end + 2 < tokens.count,
                      tokens[end + 1].text == " " || tokens[end + 1].text == "-" || tokens[end + 1].text == ".",
                      tokens[end + 2].isWord else { break }
                end += 2
                phrase += Self.normalize(tokens[end].text)
                if phraseMarkers.contains(phrase) { result.formUnion(i...end) }
            }
        }
        return result
    }

    private static let clauseConjunctions: Set<String> = [
        "and", "but", "so", "or", "because", "while", "though", "although",
        "which", "that", "when", "if", "then", "yet", "nor", "since",
        "unless", "until", "where", "who", "whose", "whereas", "however",
    ]

    /// Look up to fourteen words either side. Punctuation ends a clause, except
    /// separators within a file, command or version number, and narrow list commas
    /// (up to 4 words across a single comma not introducing a new clause).
    private func allows(_ gate: Gate, span: Range<Int>, tokens: [Token], markers: Set<Int>?) -> Bool {
        if case .always = gate { return true }
        guard let markers else { return false }
        func isCue(_ i: Int) -> Bool {
            switch gate {
            case .always: return true
            case .technical: return markers.contains(i)
            case .nearby(let words, let orTechnical):
                return (orTechnical && markers.contains(i))
                    || (!span.contains(i) && words.contains(tokens[i].text.lowercased()))
            }
        }
        if span.contains(where: isCue) { return true }
        for direction in [-1, 1] {
            var i = direction < 0 ? span.lowerBound - 1 : span.upperBound
            var words = 0
            var crossedComma = false
            var wordsPastComma = 0
            while tokens.indices.contains(i), words < 14 {
                let token = tokens[i]
                if token.isWord {
                    if isCue(i) { return true }
                    words += 1
                    if crossedComma {
                        wordsPastComma += 1
                        if wordsPastComma >= 4 { break }
                    }
                } else if token.text == "," {
                    if crossedComma { break }
                    // Check the first word immediately following the comma.
                    var k = i + 1
                    while tokens.indices.contains(k), !tokens[k].isWord {
                        if ";:!?\n".contains(tokens[k].text) { k = tokens.count; break }
                        k += 1
                    }
                    guard tokens.indices.contains(k),
                          !Self.clauseConjunctions.contains(tokens[k].text.lowercased()) else { break }
                    crossedComma = true
                    wordsPastComma = 0
                } else if ";:!?".contains(token.text) || token.text.contains(where: \.isNewline)
                    || (token.text == "." && (i + 1 == tokens.count || !tokens[i + 1].isWord)) {
                    break
                }
                i += direction
            }
        }
        return false
    }

    private func rewrite(_ tokens: [Token], markers: Set<Int>?, sentenceStart: Bool) -> String {
        var output = ""
        output.reserveCapacity(tokens.count * 4)
        var i = 0
        while i < tokens.count {
            // SpokenSyntax has already formatted the path. Keep all of its
            // components literal, including vocabulary words after a hyphen.
            if tokens[i].text == "/" {
                repeat {
                    output += tokens[i].text
                    i += 1
                } while i < tokens.count && !tokens[i].text.contains(where: \.isWhitespace)
                continue
            }
            var replaced = false
            // A word right after "." or "/" is inside a path or file name ("~/.claude",
            // ".env"): leave it, or ".env" would become "..env".
            let insidePath = i > 0 && [".", "/"].contains(tokens[i - 1].text)
            if tokens[i].isWord, !insidePath {
                let firstLow = tokens[i].text.lowercased()
                let corrLengths = corrFirstLengths[firstLow]
                let canStartCanon = canonicalPrefixes.contains(firstLow)
                if corrLengths != nil || canStartCanon {
                    let limit = min(maxTokens, tokens.count - i)
                    var bestCanonLen = 0
                    var bestCanonTerm: String?
                    if canStartCanon {
                        var norm = firstLow
                        var j = i
                        while j - i < limit {
                            if j > i {
                                let tok = tokens[j]
                                if tok.isWord {
                                    norm += tok.text.lowercased()
                                    if !canonicalPrefixes.contains(norm) { break }
                                } else if tok.text == " " {
                                    if tokens[j - 1].text == "." { break }
                                } else if tok.text != "-" && tok.text != "." {
                                    break
                                }
                            }
                            if tokens[j].isWord, let cand = canonical[norm] {
                                let len = j - i + 1
                                let blockedByCorrection: Bool
                                if let corrLengths, corrLengths.contains(len) {
                                    blockedByCorrection = corrections[Self.joinedLowercased(tokens[i..<(i + len)])] != nil
                                } else {
                                    blockedByCorrection = false
                                }
                                if !blockedByCorrection {
                                    bestCanonLen = len
                                    bestCanonTerm = cand
                                }
                            }
                            j += 1
                        }
                    }
                    var matchedTerm: String?
                    var matchedLen = 0
                    if let corrLengths {
                        for len in corrLengths where len <= limit && len >= bestCanonLen {
                            let end = i + len
                            guard tokens[end - 1].isWord else { continue }
                            if let rule = corrections[Self.joinedLowercased(tokens[i..<end])],
                               allows(rule.gate, span: i..<end, tokens: tokens, markers: markers) {
                                matchedTerm = rule.term
                                matchedLen = len
                                break
                            }
                        }
                    }
                    if matchedTerm == nil, bestCanonLen > 0 {
                        matchedTerm = bestCanonTerm
                        matchedLen = bestCanonLen
                    }
                    if let term = matchedTerm {
                        output += Self.sentenceCased(term, spoken: tokens[i].text, after: output, sentenceStart: sentenceStart)
                        i += matchedLen
                        replaced = true
                    }
                }
            }
            if !replaced {
                output += tokens[i].text
                i += 1
            }
        }
        return output
    }

    private static func joinedLowercased(_ span: ArraySlice<Token>) -> String {
        var result = ""
        for tok in span { result += tok.text.lowercased() }
        return result
    }

    /// A lowercase phrase ("pull request", "blue seal") keeps the capital the recognizer
    /// gave it at the start of a sentence. Single words ("npm", "xhigh") never do.
    private static func sentenceCased(_ term: String, spoken: String, after output: String, sentenceStart: Bool) -> String {
        guard term.contains(" "), term == term.lowercased(), spoken.first?.isUppercase == true else { return term }
        let before = output.trimmingCharacters(in: .whitespaces)
        guard (before.isEmpty && sentenceStart) || (!before.isEmpty && ".!?".contains(before.last!)) else { return term }
        return term.prefix(1).uppercased() + term.dropFirst()
    }

    private struct Token {
        let text: String
        let isWord: Bool
    }

    /// Splits into word tokens (letters, digits, apostrophes) and everything else.
    private static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var currentIsWord = false
        for ch in text {
            let isWord = ch.isLetter || ch.isNumber || ch == "'" || ch == "’"
            if !current.isEmpty, isWord != currentIsWord || !isWord {
                tokens.append(Token(text: current, isWord: currentIsWord))
                current = ""
            }
            current.append(ch)
            currentIsWord = isWord
        }
        if !current.isEmpty { tokens.append(Token(text: current, isWord: currentIsWord)) }
        return tokens
    }

    /// Lowercased, with spaces, hyphens, dots, slashes and underscores removed.
    public static func normalize(_ s: String) -> String {
        String(s.lowercased().filter { !" -._/".contains($0) })
    }

    private static let dictionary: Set<String> = {
        guard let words = try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8) else { return [] }
        return Set(words.split(separator: "\n").map { $0.lowercased() })
    }()

    /// Whether `s` is an English word, allowing simple inflections the word list lacks
    /// ("clots", "murals", "deployed", "running"). Punctuation is ignored, so "/compact"
    /// counts as "compact".
    public static func isDictionaryWord(_ s: String) -> Bool {
        let w = normalize(s)
        guard !w.isEmpty else { return false }
        if dictionary.contains(w) { return true }
        for suffix in ["s", "es", "ed", "d", "ing"] where w.hasSuffix(suffix) && w.count > suffix.count + 2 {
            let stem = String(w.dropLast(suffix.count))
            if dictionary.contains(stem) || dictionary.contains(stem + "e") { return true }
            // "running" → "run", "clotted" → "clot"
            if let last = stem.last, stem.dropLast().last == last, dictionary.contains(String(stem.dropLast())) { return true }
        }
        return false
    }

    // MARK: User file

    public static let userFileTemplate = """
        # My Murmur vocabulary
        #
        # Words and names Murmur should recognize and spell exactly as written here.
        # One term per line. Lines starting with # are comments. "## Title" starts a section.
        # To fix a word Murmur keeps mishearing, add the mishearing after a bar:
        #   Ollama | all up | a llama
        # Changes apply to your next dictation.

        ## People and places

        ## Projects

        """

    /// Creates the user file with a template if it doesn't exist yet.
    public static func ensureUserFile() throws -> URL {
        let url = userFileURL
        if !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try userFileTemplate.write(to: url, atomically: true, encoding: .utf8)
        }
        return url
    }
}
