import Foundation
import FoundationModels

// Idea c: Apple's on-device language model only PICKS between recognizer candidates; it never writes.
// Reads JSON lines {"id", "sentence" (with ___ in the open place), "options": [...], "terms": [...]}
// and prints {"id", "pick": index, "ms"}. Greedy, guided to the listed letters, one session per question.

struct Question: Decodable { var id: String; var sentence: String; var options: [String]; var terms: [String]? }

let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
guard case .available = model.availability else { print("unavailable: \(model.availability)"); exit(1) }
let letters = ["A", "B", "C", "D", "E", "F"]
let instructions = """
A speech recognizer heard a software developer dictate a message to a coding agent. One place is unclear and marked ___. \
Pick the option that the speaker most likely said. An option may be "(nothing)". Answer with its letter only.
"""
while let line = readLine() {
    let q = try JSONDecoder().decode(Question.self, from: Data(line.utf8))
    let offered = Array(zip(letters, q.options))
    let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Pick", anyOf: offered.map(\.0)), dependencies: [])
    let session = LanguageModelSession(model: model, instructions: instructions)
    var prompt = "Sentence: \(q.sentence)\n" + offered.map { "\($0): \($1.isEmpty ? "(nothing)" : $1)" }.joined(separator: "\n")
    if let terms = q.terms, !terms.isEmpty { prompt += "\nNames this speaker uses: \(terms.joined(separator: ", "))" }
    let start = ContinuousClock.now
    var pick = -1
    do {
        let answer = try await session.respond(to: prompt, schema: schema, options: GenerationOptions(sampling: .greedy, maximumResponseTokens: 8))
        pick = letters.firstIndex(of: try answer.content.value(String.self)) ?? -1
    } catch { FileHandle.standardError.write(Data("\(q.id): \(error)\n".utf8)) }
    let out: [String: Any] = ["id": q.id, "pick": pick, "ms": Int((ContinuousClock.now - start) / .milliseconds(1))]
    print(String(decoding: try JSONSerialization.data(withJSONObject: out, options: .sortedKeys), as: UTF8.self))
    fflush(stdout)
}
