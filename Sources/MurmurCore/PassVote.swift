import Foundation

/// How the user writes, as counts of their own words, pairs and triples (Witten-Bell backoff).
/// Built on this Mac from text Murmur already keeps; it only ranks words a recognizer heard.
public struct WordModel: Sendable {
    private struct Triple: Hashable { var a, b, c: Int32 }
    private var ids: [String: Int32] = ["<s>": 0, "</s>": 1]
    private var ones: [Int32: Int] = [:]
    private var twos: [UInt64: Int] = [:]
    private var threes: [Triple: Int] = [:]
    /// What follows a word, or a pair: how many times, and how many different words.
    private var afterOne: [Int32: (seen: Int, kinds: Int)] = [:]
    private var afterTwo: [UInt64: (seen: Int, kinds: Int)] = [:]
    private var total = 0

    public init(texts: some Sequence<String>) {
        for text in texts {
            for sentence in Self.sentences(text) {
                let words = [0, 0] + sentence.map { id(adding: $0) } + [1]
                for i in 2..<words.count { count(words[i - 2], words[i - 1], words[i]) }
            }
        }
    }

    private mutating func id(adding word: String) -> Int32 {
        if let known = ids[word] { return known }
        let new = Int32(ids.count)
        ids[word] = new
        return new
    }

    private mutating func count(_ a: Int32, _ b: Int32, _ c: Int32) {
        ones[c, default: 0] += 1
        total += 1
        let pair = Self.pair(b, c), context = Self.pair(a, b), triple = Triple(a: a, b: b, c: c)
        afterOne[b, default: (0, 0)].seen += 1
        if twos.updateValue((twos[pair] ?? 0) + 1, forKey: pair) == nil { afterOne[b]!.kinds += 1 }
        afterTwo[context, default: (0, 0)].seen += 1
        if threes.updateValue((threes[triple] ?? 0) + 1, forKey: triple) == nil { afterTwo[context]!.kinds += 1 }
    }

    private static func pair(_ a: Int32, _ b: Int32) -> UInt64 { UInt64(UInt32(bitPattern: a)) << 32 | UInt64(UInt32(bitPattern: b)) }

    /// Log probability of `text` as one sentence.
    public func score(_ text: String) -> Double {
        let words = [0, 0] + Self.words(text).map { ids[$0] ?? -1 } + [1]
        var sum = 0.0
        for i in 2..<words.count {
            let (a, b, c) = (words[i - 2], words[i - 1], words[i])
            var p = (Double(ones[c] ?? 0) + 0.5) / Double(total + 20000)
            if let next = afterOne[b] { p = (Double(twos[Self.pair(b, c)] ?? 0) + Double(next.kinds) * p) / Double(next.seen + next.kinds) }
            if let next = afterTwo[Self.pair(a, b)] {
                p = (Double(threes[Triple(a: a, b: b, c: c)] ?? 0) + Double(next.kinds) * p) / Double(next.seen + next.kinds)
            }
            sum += log(p)
        }
        return sum
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().replacing("’", with: "'").matches(of: /[a-z0-9][a-z0-9.'@\/_\-]*[a-z0-9]|[a-z0-9]/).map { String($0.output) }
    }

    static func sentences(_ text: String) -> [[String]] {
        text.replacing(/([.?!])\s+/, with: { "\($0.output.1)\n" }).split(separator: "\n").map { words(String($0)) }.filter { !$0.isEmpty }
    }
}

/// Word-by-word vote between several recognitions of the same audio. The first one leads: it sets
/// punctuation and capitals, and wins ties.
public enum PassVote {
    public struct Word: Sendable, Equatable {
        public var text: String
        public var confidence: Double
        /// What is compared: no case, no punctuation around it.
        let key: String

        public init(_ text: String, confidence: Double) {
            self.text = text
            self.confidence = confidence
            let bare = text.trimmingCharacters(in: PassVote.edge).lowercased()
            key = bare.isEmpty ? text : bare
        }
    }

    static let edge = CharacterSet(charactersIn: " \t.,!?;:\"“”()")

    /// Whole words from a recognizer's runs, which may split or join them anywhere. A word is as
    /// sure as its least sure part.
    public static func words(runs: [(text: String, confidence: Double)]) -> [Word] {
        var out: [Word] = [], text = "", confidence = 1.0
        func close() {
            if !text.isEmpty { out.append(Word(text, confidence: confidence)) }
            (text, confidence) = ("", 1)
        }
        for run in runs {
            for character in run.text {
                if character.isWhitespace { close(); continue }
                text.append(character)
                confidence = min(confidence, run.confidence)
            }
        }
        close()
        return out
    }

    /// One place in the sentence: what each pass heard there. A pass that is absent heard nothing.
    typealias Slot = [Int: Word]

    /// Lines the passes up, one after another, at the least cost.
    static func align(_ passes: [[Word]]) -> [Slot] {
        var slots = (passes.first ?? []).map { [0: $0] }
        for (n, heard) in passes.enumerated().dropFirst() {
            let keys = slots.map { Set($0.values.map(\.key)) }
            // Cheap to skip a place other passes skipped too.
            let gap = slots.map { $0.count < n ? 0.6 : 1.0 }
            var cost = Array(repeating: Array(repeating: 0.0, count: heard.count + 1), count: slots.count + 1)
            for i in slots.indices { cost[i + 1][0] = cost[i][0] + gap[i] }
            for j in heard.indices { cost[0][j + 1] = Double(j + 1) }
            func swap(_ i: Int, _ j: Int) -> Double { cost[i][j] + (keys[i].contains(heard[j].key) ? 0 : 1.2) }
            for i in slots.indices {
                for j in heard.indices {
                    cost[i + 1][j + 1] = min(swap(i, j), cost[i][j + 1] + gap[i], cost[i + 1][j] + 1)
                }
            }
            var merged: [Slot] = [], i = slots.count, j = heard.count
            while i > 0 || j > 0 {
                if i > 0, j > 0, abs(cost[i][j] - swap(i - 1, j - 1)) < 1e-9 {
                    merged.append(slots[i - 1].merging([n: heard[j - 1]]) { $1 })
                    i -= 1; j -= 1
                } else if i > 0, abs(cost[i][j] - cost[i - 1][j] - gap[i - 1]) < 1e-9 {
                    merged.append(slots[i - 1])
                    i -= 1
                } else {
                    merged.append([n: heard[j - 1]])
                    j -= 1
                }
            }
            slots = merged.reversed()
        }
        return slots
    }

    /// Votes per word, nil meaning "nothing was said", best first; the earlier pass wins a tie.
    static func votes(_ slot: Slot, weights: [Double]) -> [(key: String?, votes: Double)] {
        var out: [(key: String?, votes: Double)] = []
        for (n, weight) in weights.enumerated() {
            let word = slot[n]
            // Hearing nothing counts little: at 0.5 the vote dropped a quarter more real words from short
            // dictations and got no more right (2026-12-24).
            let amount = weight * (word.map { 0.3 + 0.7 * $0.confidence } ?? 0.3)
            if let i = out.firstIndex(where: { $0.key == word?.key }) { out[i].votes += amount } else { out.append((word?.key, amount)) }
        }
        let best = out.indices.max { out[$0].votes < out[$1].votes || (out[$0].votes == out[$1].votes && $0 > $1) }!
        out.insert(out.remove(at: best), at: 0)
        return out
    }

    private static func bare(_ word: String) -> String {
        String(word.reversed().drop { ".,!?;:".contains($0) }.reversed())
    }

    static func write(_ slots: [Slot], _ chosen: [String?]) -> String {
        var out: [String] = []
        for (slot, key) in zip(slots, chosen) {
            guard let key, let said = slot.sorted(by: { $0.key < $1.key }).first(where: { $0.value.key == key }) else { continue }
            var text = said.value.text
            if let first = slot[0], first.key != key {
                text = bare(text) + first.text.dropFirst(bare(first.text).count)
                if first.text.first?.isUppercase == true, out.last.map({ ".!?".contains($0.last!) }) ?? true {
                    text = text.prefix(1).uppercased() + text.dropFirst()
                }
            }
            // A lone "." in place of a word leaves nothing.
            if !text.isEmpty { out.append(text) }
        }
        return out.joined(separator: " ")
    }

    /// The text the passes agree on. Where they disagree, each other word is written out through
    /// `typed` (the vocabulary fixes) and taken when votes and `model` together prefer it.
    public static func combine(_ passes: [[Word]], weights: [Double], model: WordModel?, modelWeight: Double = 0.1,
                               typed: (String) -> String) -> String {
        let lead = passes.firstIndex { !$0.isEmpty } ?? 0
        // A pass that failed or heard nothing at all gets no say.
        let kept = passes.indices.filter { $0 >= lead && !passes[$0].isEmpty }
        guard kept.count > 1 else { return kept.first.map { passes[$0].map(\.text).joined(separator: " ") } ?? "" }
        let slots = align(kept.map { passes[$0] })
        let votes = slots.map { Self.votes($0, weights: kept.map { weights[$0] }) }
        var chosen = votes.map { $0[0].key }
        guard let model else { return write(slots, chosen) }

        func cost(_ i: Int, _ other: Int) -> Double { log(votes[i][other].votes / votes[i][0].votes) }
        var swaps: [(places: [Int: String?], cost: Double)] = []
        for i in votes.indices {
            for a in votes[i].indices.dropFirst() {
                swaps.append(([i: votes[i][a].key], cost(i, a)))
                guard i + 1 < votes.count else { continue }
                for b in votes[i + 1].indices.dropFirst() {
                    swaps.append(([i: votes[i][a].key, i + 1: votes[i + 1][b].key], cost(i, a) + cost(i + 1, b)))
                }
            }
        }
        guard !swaps.isEmpty else { return write(slots, chosen) }
        let base = model.score(typed(write(slots, chosen)))
        let gains = swaps.enumerated().map { n, swap in
            var other = chosen
            for (i, key) in swap.places { other[i] = key }
            return (n: n, gain: swap.cost + modelWeight * (model.score(typed(write(slots, other))) - base))
        }.filter { $0.gain > 0 }.sorted { ($1.gain, $0.n) < ($0.gain, $1.n) }
        var taken: Set<Int> = []
        for (n, _) in gains {
            // Neighbours were tried as a pair; two untried ones aren't combined.
            guard swaps[n].places.keys.allSatisfy({ taken.isDisjoint(with: [$0 - 1, $0, $0 + 1]) }) else { continue }
            for (i, key) in swaps[n].places { chosen[i] = key; taken.insert(i) }
        }
        return write(slots, chosen)
    }
}
