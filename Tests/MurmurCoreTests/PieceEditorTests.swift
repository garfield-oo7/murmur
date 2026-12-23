import Foundation
@testable import MurmurCore
import Testing

/// A text box whose keys land only after `lag` more accessibility reads, like a busy app.
@MainActor private final class FakeBox: EditableField {
    var units: [UInt16]
    var selected: Range<Int>
    var pending: [String] = []
    var lag: Int
    private var reads = 0
    var refusesSelection = false
    var ignoresSelection = false
    var dropsNextSelections = 0
    var refusalAfter: Int?
    /// Freezes the whole process once, on this read, as a busy Mac does.
    var stallsOnRead: Int?, allReads = 0
    var typed = 0, events: [String] = []

    init(_ text: String, caret: Int? = nil, lag: Int = 0) {
        units = Array(text.utf16)
        let at = caret ?? units.count
        selected = at..<at
        self.lag = lag
    }
    var text: String { String(decoding: units, as: UTF16.self) }

    private func tick() {
        reads += 1
        allReads += 1
        if allReads == stallsOnRead { usleep(600_000) }
        guard !pending.isEmpty, reads > lag else { return }
        reads = 0
        let new = Array(pending.removeFirst().utf16)
        units.replaceSubrange(selected, with: new)
        selected = selected.lowerBound + new.count..<selected.lowerBound + new.count
    }
    func select(_ range: Range<Int>) async -> Bool {
        if refusesSelection { return false }
        if dropsNextSelections > 0 { dropsNextSelections -= 1; return true }
        if !ignoresSelection, range.upperBound <= units.count { selected = range }
        return true
    }
    func selection() async -> Range<Int>? { tick(); return selected }
    func text(in range: Range<Int>) async -> String? {
        tick()
        return range.upperBound <= units.count ? String(decoding: units[range], as: UTF16.self) : nil
    }
    func refusal() async -> String? { refusalAfter.map { typed >= $0 } == true ? "focus moved" : nil }
    func type(_ chunk: String) async { typed += 1; events.append(chunk); pending.append(chunk) }
}

@MainActor @Suite struct PieceEditorTests {
    private let live = "Check the merge cue again before we ship the new release to every user today"
    private let final = "Check the merge queue again before we ship the new release to all users today."

    @Test(arguments: [0, 1, 3, 10])
    func editsOnlyWhatChangedHoweverLateKeysLand(lag: Int) async {
        let box = FakeBox("Hello 👋 there. " + live + " and what follows", caret: ("Hello 👋 there. " + live).utf16.count, lag: lag)
        let outcome = await PieceEditor.edit(box, typed: live, at: "Hello 👋 there. ".utf16.count, to: final)
        #expect(outcome == .done)
        #expect(box.text == "Hello 👋 there. " + final + " and what follows")
        let end = ("Hello 👋 there. " + final).utf16.count
        #expect(box.selected == end..<end)
        #expect(box.events.joined().count < 20)
    }

    /// Time this process spent frozen says nothing about whether the keys are coming.
    @Test(arguments: 1...12)
    func aStallOnABusyMacDoesNotAbandonTheEdit(read: Int) async {
        let box = FakeBox(live, lag: 10)
        box.stallsOnRead = read
        #expect(await PieceEditor.edit(box, typed: live, at: 0, to: final) == .done)
        #expect(box.text == final)
    }

    @Test func aBoxThatRefusesSelectionsIsLeftUntouched() async {
        for refuses in [true, false] {
            let box = FakeBox(live)
            box.refusesSelection = refuses
            box.ignoresSelection = !refuses
            let outcome = await PieceEditor.edit(box, typed: live, at: 0, to: "Check the merge queue again", patience: .milliseconds(5))
            #expect(box.text == live)
            #expect(box.events.isEmpty)
            #expect(outcome == .unsupported(text: live))
        }
    }

    /// T3 leaves the break out of its accessibility text altogether.
    @Test(arguments: ["\nNext paragraph", "Next paragraph"])
    func anotherParagraphAfterTheCaretFallsBack(after: String) async {
        let box = FakeBox(live + after, caret: live.utf16.count)
        #expect(await PieceEditor.edit(box, typed: live, at: 0, to: final) == .notHere(text: live))
        #expect(box.events.isEmpty)
    }

    @Test func aDroppedSelectionIsAskedForAgain() async {
        let box = FakeBox(live)
        box.dropsNextSelections = 2
        #expect(await PieceEditor.edit(box, typed: live, at: 0, to: final) == .done)
        #expect(box.text == final)
    }

    @Test func losingFocusStopsBeforeAnyMoreKeys() async {
        let box = FakeBox(live)
        box.refusalAfter = 1
        guard case .stopped("focus moved", let text) = await PieceEditor.edit(box, typed: live, at: 0, to: final) else { return #expect(Bool(false)) }
        #expect(text == box.text)
        #expect(box.typed == 1)
    }

    @Test func noTwoKeyEventsInARowStartWithASpace() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            // Several live edits one after another, each starting with a space as they usually do.
            let edits = (0..<4).map { _ in String((0..<Int.random(in: 1...9, using: &random)).flatMap { _ in " " + String(repeating: "x", count: Int.random(in: 1...12, using: &random)) }) }
            let events = edits.flatMap { LiveEdit.chunks(of: $0) }
            #expect(events.joined() == edits.joined())
            #expect(events.allSatisfy { !$0.isEmpty && $0.utf16.count <= 20 })
            #expect(zip(events, events.dropFirst()).allSatisfy { !($0.first == " " && $1.first == " ") })
        }
        #expect(LiveEdit.chunks(of: " next") == [" nex", "t"])
        #expect(LiveEdit.chunks(of: "") == [])
        #expect(LiveEdit.chunks(of: "👩‍👩‍👧👩‍👩‍👧👩‍👩‍👧") == ["👩‍👩‍👧👩‍👩‍👧", "👩‍👩‍👧"])
    }
}
