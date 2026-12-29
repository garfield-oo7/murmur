@testable import MurmurCore
import Testing

@Suite struct LiveEditPiecesTests {
    /// What the field holds after the pieces, done in order.
    private func applied(_ pieces: [LiveEdit.Piece], to text: String) -> String {
        var units = Array(text.utf16)
        for piece in pieces {
            let range = piece.offset..<(piece.offset + piece.deleted.utf16.count)
            #expect(String(decoding: units[range], as: UTF16.self) == piece.deleted)
            units.replaceSubrange(range, with: Array(piece.typing.utf16))
        }
        return String(decoding: units, as: UTF16.self)
    }

    @Test func onlyTheChangedWordsAreTouched() {
        let old = "Check the merge cue again before we ship the new release to every user today."
        let new = "Check the merge queue again before we ship the new release to all users today."
        let pieces = LiveEdit.pieces(from: old, to: new)
        #expect(pieces == [.init(offset: 60, deleted: "every user", typing: "all users"), .init(offset: 16, deleted: "c", typing: "que")])
        #expect(applied(pieces, to: old) == new)
    }

    @Test(arguments: [
        ("one two three", "one three"), ("one two three", "two three"), ("one two three", "one two"), ("a", "b"), ("", "New text."), ("same", "same"),
        ("one three", "one two three"), ("ship it", "Ship it."), (" leading space", " leading spaces"), ("👩‍👩‍👧 is here now", "👩‍👩‍👧 was here now"),
        ("the café is open and the shop is shut", "the cafe was open and the shops are shut"), ("trailing ", "trailing"), ("a b c d e f", "f e d c b a"),
    ])
    func thePiecesMakeTheTarget(old: String, new: String) {
        let pieces = LiveEdit.pieces(from: old, to: new)
        #expect(applied(pieces, to: old) == new)
        #expect(pieces.allSatisfy { !$0.typing.isEmpty })
        #expect(zip(pieces, pieces.dropFirst()).allSatisfy { $0.offset >= $1.offset + $1.deleted.utf16.count })
    }

    @Test func randomEditsAlwaysMakeTheTarget() {
        var random = SystemRandomNumberGenerator()
        let list = ["the", "queue", "cue,", "Ship", "it.", "👍", "a", "naïve", "it's", "main.swift"]
        func text() -> [String] { (0..<Int.random(in: 1...30, using: &random)).map { _ in list.randomElement(using: &random)! } }
        for _ in 0..<2000 {
            let old = text()
            var new = old
            for _ in 0..<Int.random(in: 0...4, using: &random) {
                let i = Int.random(in: 0..<max(new.count, 1), using: &random)
                switch Int.random(in: 0...2, using: &random) {
                case 0 where new.count > 1: new.remove(at: i)
                case 1: new.insert(list.randomElement(using: &random)!, at: i)
                default: new[i] = list.randomElement(using: &random)!
                }
            }
            let (a, b) = (old.joined(separator: " "), new.joined(separator: " "))
            #expect(applied(LiveEdit.pieces(from: a, to: b), to: a) == b)
        }
    }

    @Test func quotesTheAppCurledStayAsTheyAre() {
        #expect(LiveEdit.pieces(from: "it’s fine", to: "it's fine").isEmpty)
        #expect(LiveEdit.pieces(from: "it’s fine and done", to: "it's fine and dusted") == [.init(offset: 15, deleted: "one", typing: "usted")])
    }

    @Test func aMismatchIsDescribedWithoutItsWords() {
        let typed = "please check the merge queue before the release goes out to everyone"
        let holed = typed.replacingOccurrences(of: " before the release", with: "")
        #expect(LiveEdit.mismatch(typed: typed, beforeCaret: "Hi. " + holed) == "typed 68, 22 match back from the caret, then typed letter but found letter, 19 missing there")
        #expect(LiveEdit.mismatch(typed: "ab cd", beforeCaret: "a. cd") == "typed 5, 3 match back from the caret, then typed letter but found full stop")
        #expect(LiveEdit.mismatch(typed: "ab", beforeCaret: "") == "typed 2, 0 match back from the caret, then typed letter but found nothing")
    }
}
