import Foundation
import MurmurCore
import Testing

struct PersonalVocabularyTests {
    @Test func additionsWorkOnTheNextLoadAndUndoRestoresTheExactFile() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let original = "# My words\nKnownName"
        try original.write(to: url, atomically: true, encoding: .utf8)
        let saved = try PersonalVocabulary.save(term: " NorthStudio ", heard: "north studio", in: url)
        #expect(Vocabulary.load(userFile: url).canonicalize("Send this to north studio.") == "Send this to NorthStudio.")
        #expect(throws: PersonalVocabulary.Problem.duplicate) {
            try PersonalVocabulary.save(term: "NorthStudio", heard: "north studio", in: url)
        }
        try saved.undo()
        #expect(try String(contentsOf: url, encoding: .utf8) == original)
    }

    @Test func undoNeverOverwritesAnExternalEdit() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data().write(to: url)
        let addition = try PersonalVocabulary.save(term: "Murmur", heard: "", in: url)
        try Data("New changes".utf8).write(to: url)
        #expect(throws: PersonalVocabulary.Problem.changed) { try addition.undo() }
        #expect(try String(contentsOf: url, encoding: .utf8) == "New changes")
        for invalid in ["", "  ", "one | two", "a\nb", "!always", "#header"] {
            #expect(throws: PersonalVocabulary.Problem.invalid) { try PersonalVocabulary.save(term: invalid, heard: "", in: url) }
        }
    }
}
