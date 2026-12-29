import ApplicationServices
import Foundation
import MurmurCore
import Testing
@testable import MurmurKit

@MainActor struct MurmurHostTests {
    @Test func releaseOnlyNeverRetargetsAChangeInFocus() {
        let initial = TextInserter.Field(pid: 11, element: AXUIElementCreateApplication(11))
        let other = TextInserter.Field(pid: 12, element: AXUIElementCreateApplication(12))
        var destination = TextInserter.Destination(pid: 10)
        #expect(destination.accepts(.init(pid: 10, field: nil, text: "")))
        #expect(!destination.accepts(.init(pid: 9, field: nil, text: "")))
        destination.field = initial
        #expect(destination.accepts(.init(pid: 10, field: initial, text: "")))
        #expect(!destination.accepts(.init(pid: 10, field: other, text: "")))
        #expect(!destination.accepts(.init(pid: 10, field: nil, text: "")))
        #expect(!destination.accepts(.init(pid: 12, field: initial, text: "")))
        #expect(!TextInserter.Destination(pid: nil).accepts(.init(pid: nil, field: nil, text: "")))
    }

    @Test func oneInsertIsTheDefaultAndExplicitLivePreferencesSurvive() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        LiveTyper.migrate(in: defaults)
        #expect(!LiveTyper.enabled(in: defaults))
        defaults.set(true, forKey: "showLiveText")
        LiveTyper.migrate(in: defaults)
        #expect(LiveTyper.enabled(in: defaults))
        defaults.set("off", forKey: "liveTextPlacement")
        LiveTyper.migrate(in: defaults)
        #expect(LiveTyper.enabled(in: defaults))
        defaults.removeObject(forKey: LiveTyper.enabledKey)
        LiveTyper.migrate(in: defaults)
        #expect(!LiveTyper.enabled(in: defaults))
    }

    @Test func aHostStaysDormantUntilOptIn() {
        let host = MurmurHost()
        host.setMeetingActive(true)
        host.setMeetingActive(false)
        host.stop()
        #expect(!host.isRunning)
        #expect(!host.isDictating)
        #expect(host.unavailableReason == nil)
    }

    @Test func twoHostsCannotClaimTheSameMicrophoneAndShortcut() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try withExtendedLifetime(#require(DictationOwnership(directory: folder))) {
            #expect(DictationOwnership(directory: folder) == nil)
        }
        #expect(DictationOwnership(directory: folder) != nil)
    }

    @Test func incomingMeetingBlocksPressesEvenWithAFileSource() {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = DictationHistory(file: HistoryFile(url: folder.appending(path: "example.jsonl")))
        let controller = DictationController(embedded: true, history: history)
        controller.testAudio = folder.appending(path: "never-opened.wav")
        controller.setSuspended(true)
        #expect(!controller.keyDown())
        #expect(controller.state == .idle)
        #expect(controller.lastError == nil)
        var starts = 0
        controller.practice(start: { starts += 1 }, receive: { _ in Issue.record("Unexpected sample") })
        #expect(starts == 0)
        #expect(!controller.isPracticing)
        controller.setSuspended(false)
        #expect(!controller.isSuspended)
        controller.practice(start: { starts += 1 }, receive: { _ in Issue.record("Unexpected sample") })
        #expect(starts == 1)
        #expect(!controller.isPracticing)
    }

    @Test func hiddenRecorderCannotReregisterDuringAMeeting() {
        let keys = HotkeyManager()
        keys.setEnabled(false)
        keys.suspend()
        keys.resume()
        #expect(!keys.isRegistered)
        #expect(!keys.change(to: .default))
        keys.stop()
    }

    @Test(arguments: [false, true])
    func meetingDiscardsQueuedAndInFlightPastes(evenIfWriting: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = HistoryFile(url: folder.appending(path: "example.jsonl"))
        try file.append(HistoryEntry(heard: "Hello", text: "Hello", outcome: .notInserted))
        let controller = DictationController(embedded: true, history: DictationHistory(file: file))
        var started = false
        var written: [String] = []
        controller.writeText = { text, _, _, _ in
            started = true
            try await Task.sleep(for: .milliseconds(50))
            written.append(text)
        }
        controller.pasteLast()
        #expect(controller.state == .finalizing)
        let deadline = ContinuousClock.now + .seconds(2)
        if evenIfWriting {
            while !started && ContinuousClock.now < deadline { await Task.yield() }
            #expect(started)
        }
        controller.setSuspended(true)
        controller.setSuspended(false)
        while controller.state != .idle && ContinuousClock.now < deadline { await Task.yield() }
        #expect(controller.state == .idle)
        #expect(controller.lastError == nil)
        #expect(controller.recoverableText == "Hello")
        #expect(written.isEmpty)
        controller.pasteLast()
        while controller.state != .idle && ContinuousClock.now < deadline { await Task.yield() }
        #expect(written == ["Hello"])
    }

    @Test func historyKeepsFinishTimeSeparateFromRecognitionAndClearsInOrder() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = HistoryFile(url: folder.appending(path: "history.jsonl"))
        let legacy = HistoryEntry(heard: "Hello", text: "Hello", outcome: .inserted, latencyMs: 75)
        try file.append(legacy)
        let history = DictationHistory(file: file)
        #expect(history.recent.first?.insertionMs == nil)
        let newer = HistoryEntry(heard: "test", text: "Test", outcome: .inserted, latencyMs: 45, insertionMs: 79)
        try file.append(newer)
        let entries = await history.entries()
        #expect(entries.count == 2)
        #expect(entries.last?.latencyMs == 45)
        #expect(entries.last?.insertionMs == 79)
        history.clear()
        #expect(await history.entries().isEmpty)
        #expect(history.recent.isEmpty)
    }
}
