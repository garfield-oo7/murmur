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
    /// A busy page: accepts selections, and carries them out only from this read on.
    /// Carries out waiting selections one per read, and notes any that lands after a key was pressed.
    var oneSelectionPerRead = false, selectedWhileTyped = false
    var typesBefore: Int?, clicksOnRefusal: Int?
    var clickAfterFirstChunk = false
    var firstSelection: Range<Int>?
    var selectsFromRead = 0, waiting: [Range<Int>] = []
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
        if allReads >= selectsFromRead, !waiting.isEmpty {
            if !pending.isEmpty { selectedWhileTyped = true }
            if oneSelectionPerRead { selected = waiting.removeFirst() } else { selected = waiting.last!; waiting = [] }
        }
        guard !pending.isEmpty, reads > lag else { return }
        reads = 0
        let new = Array(pending.removeFirst().utf16)
        units.replaceSubrange(selected, with: new)
        selected = selected.lowerBound + new.count..<selected.lowerBound + new.count
        if clickAfterFirstChunk && typed == 1 { selected = 3..<3 }
    }
    func select(_ range: Range<Int>) async -> Bool {
        if firstSelection == nil { firstSelection = range }
        if refusesSelection { return false }
        if dropsNextSelections > 0 { dropsNextSelections -= 1; return true }
        if ignoresSelection || range.upperBound > units.count { return true }
        if allReads < selectsFromRead || !waiting.isEmpty { waiting.append(range) } else { selected = range }
        return true
    }
    func selection() async -> Range<Int>? { tick(); return selected }
    func text(in range: Range<Int>) async -> String? {
        tick()
        return range.upperBound <= units.count ? String(decoding: units[range], as: UTF16.self) : nil
    }
    func refusal() async -> String? {
        if let click = clicksOnRefusal { selected = click..<click }
        return refusalAfter.map { typed >= $0 } == true ? "focus moved" : nil
    }
    func type(_ chunk: String) async -> Bool {
        if typed == typesBefore { return false }
        typed += 1; events.append(chunk); pending.append(chunk)
        return true
    }
}

/// One at a time: the tests that freeze the main thread would freeze the others too.
@MainActor @Suite(.serialized) struct PieceEditorTests {
    private let live = "Check the merge cue again before we ship the new release to every user today"
    private let final = "Check the merge queue again before we ship the new release to all users today."

    @Test(arguments: [0, 1, 3, 10])
    func editsOnlyWhatChangedHoweverLateKeysLand(lag: Int) async {
        let box = FakeBox("Hello 👋 there. " + live, lag: lag)
        #expect(await PieceEditor.edit(box, typed: live, at: "Hello 👋 there. ".utf16.count, to: final) == .done)
        #expect(box.text == "Hello 👋 there. " + final)
        #expect(box.selected == box.units.count..<box.units.count)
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

    /// The caller may delete back only after `.untouched`, so it must mean nothing is on its way.
    @Test func onlyARefusalLetsTheCallerDeleteBack() async {
        let refuses = FakeBox(live)
        refuses.refusesSelection = true
        #expect(await PieceEditor.edit(refuses, typed: live, at: 0, to: final) == .untouched)

        let ignores = FakeBox(live)
        ignores.ignoresSelection = true
        guard case .stopped(_, let text) = await PieceEditor.edit(ignores, typed: live, at: 0, to: final, patience: .milliseconds(100)) else { return #expect(Bool(false)) }
        #expect(text == live)
        for box in [refuses, ignores] {
            #expect(box.text == live)
            #expect(box.events.isEmpty)
        }
    }

    @Test func aBusyPageThatSelectsLateStillGetsTheEdit() async {
        let box = FakeBox("My own words. " + live)
        box.selectsFromRead = 300
        #expect(await PieceEditor.edit(box, typed: live, at: 14, to: final) == .done)
        #expect(box.text == "My own words. " + final)
    }

    @Test func aPageBusyForTooLongGetsNoKeysAndItsCaretBack() async {
        let box = FakeBox("My own words. " + live)
        box.selectsFromRead = 10_000
        guard case .stopped = await PieceEditor.edit(box, typed: live, at: 14, to: final, patience: .milliseconds(200)) else { return #expect(Bool(false)) }
        #expect(box.events.isEmpty)
        #expect(box.waiting.last == box.units.count..<box.units.count)
    }

    /// T3's accessibility text has nothing between paragraphs, so any text after the caret may be the next one.
    @Test(arguments: ["\nNext paragraph", "Next paragraph", " next paragraph", "\n"])
    func anythingAfterTheCaretLeavesTheBoxUntouched(after: String) async {
        let box = FakeBox(live + after, caret: live.utf16.count)
        #expect(await PieceEditor.edit(box, typed: live, at: 0, to: final) == .untouched)
        #expect(box.events.isEmpty)
        #expect(box.selected == live.utf16.count..<live.utf16.count)
    }

    @Test func aClickDuringTheEditGetsNoKeysAndKeepsItsPlace() async {
        let box = FakeBox("My own words. " + live)
        box.clicksOnRefusal = 5
        guard case .stopped("the caret moved", _) = await PieceEditor.edit(box, typed: live, at: 14, to: final) else { return #expect(Bool(false)) }
        #expect(box.events.isEmpty)
        #expect(box.selected == 5..<5)
    }

    @Test func anotherAppInFrontStopsBetweenKeys() async {
        let box = FakeBox(live)
        box.typesBefore = 1
        guard case .stopped = await PieceEditor.edit(box, typed: live, at: 0, to: final) else { return #expect(Bool(false)) }
        #expect(box.events.count == 1)
    }

    @Test func clickBetweenChunksStopsBeforeTypingIntoEarlierWords() async {
        let prefix = "Never edit my own note. "
        let box = FakeBox(prefix + "draft")
        box.clickAfterFirstChunk = true
        let result = await PieceEditor.edit(box, typed: "draft", at: prefix.utf16.count,
                                              to: "a completely different and much longer paragraph", patience: .milliseconds(100))
        guard case .stopped = result else { return #expect(Bool(false)) }
        #expect(box.events.count == 1)
        #expect(box.text.hasPrefix(prefix))
        #expect(box.selected == 3..<3)
    }

    @Test func moveBeforeFirstSelectionCannotPullTheCaretBack() async {
        let box = FakeBox(live, caret: 3)
        guard case .stopped = await PieceEditor.edit(box, typed: live, at: 0, to: final) else { return #expect(Bool(false)) }
        #expect(box.firstSelection == nil)
        #expect(box.events.isEmpty)
        #expect(box.selected == 3..<3)
    }

    @Test func anotherFieldBeforeSelectionGetsNoFocusChange() async {
        let box = FakeBox(live)
        box.refusalAfter = 0
        guard case .stopped = await PieceEditor.edit(box, typed: live, at: 0, to: final) else { return #expect(Bool(false)) }
        #expect(box.firstSelection == nil)
    }

    /// Selected words would be replaced by the user's next key.
    @Test func anotherAppInFrontBeforeTheFirstKeyLeavesNoSelection() async {
        let box = FakeBox(live)
        box.typesBefore = 0
        guard case .stopped = await PieceEditor.edit(box, typed: live, at: 0, to: final) else { return #expect(Bool(false)) }
        #expect(box.text == live)
        #expect(box.selected == live.utf16.count..<live.utf16.count)
    }

    /// Copies of a request that pile up on a frozen page may run after the first one shows.
    @Test func repeatedRequestsAreAllDoneBeforeTheFirstKey() async {
        let box = FakeBox("My own words. " + live)
        box.selectsFromRead = 300
        box.oneSelectionPerRead = true
        #expect(await PieceEditor.edit(box, typed: live, at: 14, to: final) == .done)
        #expect(box.text == "My own words. " + final)
        #expect(!box.selectedWhileTyped)
    }

    @Test func noPieceStartsWithASpace() {
        for (from, to) in [("a follow-up on the long-term plan", "a follow up on the long term plan"),
                           ("Ask ElevenLabs about the voices we need", "Ask Eleven Labs about the new voices we need"), (live, final)] {
            let pieces = LiveEdit.pieces(from: from, to: to)
            #expect(pieces.allSatisfy { $0.typing.first?.isWhitespace == false })
            var text = Array(from.utf16)
            for p in pieces { text.replaceSubrange(p.offset..<p.offset + p.deleted.utf16.count, with: Array(p.typing.utf16)) }
            #expect(String(decoding: text, as: UTF16.self) == to)
        }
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
