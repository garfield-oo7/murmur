import AppKit
import AVFoundation
import Foundation
import Testing
@testable import MurmurKit

/// Stands in for `EngineSource`, so that no test opens an audio engine.
@MainActor private final class FakeMicrophone: SpareSource {
    nonisolated let pipe = InputPipe()
    nonisolated let name = "fake"
    /// What `AVAudioEngineConfigurationChange` would name.
    nonisolated(unsafe) let engine = NSObject()
    nonisolated var engineID: ObjectIdentifier { ObjectIdentifier(engine) }
    nonisolated var isOpen: Bool { MainActor.assumeIsolated { opened } }
    var opened = false, starts = 0, stops = 0
    var startError: (any Error)?
    /// Set to hold `open()` until `finishOpening()`.
    var holdsOpening = false
    private var waiter: CheckedContinuation<Void, Never>?
    var isOpening: Bool { waiter != nil }

    @MainActor func open() async throws {
        if holdsOpening { await withCheckedContinuation { waiter = $0 } }
        opened = true
    }
    func finishOpening() { waiter?.resume(); waiter = nil }
    @MainActor func start() async throws {
        starts += 1
        if let startError { throw startError }
    }
    @MainActor func stop() async { stops += 1; opened = false }
    func stopped() async {}
}

@MainActor private final class Bench {
    let center = NotificationCenter(), workspace = NotificationCenter()
    let spare: SpareMicrophone
    var made: [FakeMicrophone] = []
    var invalidations = 0
    /// Applied to each microphone made.
    var configure: (FakeMicrophone) -> Void = { _ in }

    init() {
        spare = SpareMicrophone(center: center, workspace: workspace, settle: .milliseconds(5))
        // As in DictationController.
        spare.onInvalidated = { [weak self] in
            self?.invalidations += 1
            Task { await self?.prepare() }
        }
    }
    func prepare() async {
        await spare.prepare {
            let microphone = FakeMicrophone()
            configure(microphone)
            made.append(microphone)
            return microphone
        }
    }
    /// As DictationSession.begin does.
    func press() async -> FakeMicrophone? {
        await spare.start { source in
            do { try await source.start() } catch { await source.stop(); throw error }
            return source
        } as? FakeMicrophone
    }
    func until(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }
    func settle() async { try? await Task.sleep(for: .milliseconds(60)) }
}

@MainActor struct SpareMicrophoneTests {
    private let bench = Bench()

    @Test func onlyAPressStartsIt() async {
        await bench.prepare()
        bench.center.post(name: AVCaptureDevice.wasConnectedNotification, object: nil)
        await bench.until { bench.made.count == 2 && bench.made[1].opened }
        bench.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        await bench.until { bench.made.count == 3 && bench.made[2].opened }
        #expect(bench.made.allSatisfy { $0.starts == 0 })
        let started = await bench.press()
        #expect(started === bench.made[2])
        #expect(bench.made.map(\.starts) == [0, 0, 1] && bench.made.map(\.stops) == [1, 1, 0])
        #expect(await bench.press() == nil)
    }

    @Test(arguments: [DictationError.microphoneStuck, DictationError.noMicrophone, CocoaError(.fileNoSuchFile)] as [any Error])
    func anyFailureLeavesRoomForAFreshOne(error: any Error) async {
        bench.configure = { $0.startError = error }
        await bench.prepare()
        #expect(await bench.press() == nil)
        #expect(bench.made[0].starts == 1 && bench.made[0].stops == 1)
        #expect(await bench.press() == nil)
        #expect(bench.made[0].starts == 1)
    }

    @Test(arguments: [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification, NSWorkspace.didWakeNotification])
    func aChangeWhileOpeningThrowsItAway(name: Notification.Name) async {
        bench.configure = { [bench] in $0.holdsOpening = bench.made.isEmpty }
        let first = Task { await bench.prepare() }
        await bench.until { bench.made.first?.isOpening == true }
        (name == NSWorkspace.didWakeNotification ? bench.workspace : bench.center).post(name: name, object: nil)
        // The next one doesn't wait for the old one, which may be stuck.
        await bench.until { bench.made.count == 2 && bench.made[1].opened }
        bench.made[0].finishOpening()
        await first.value
        #expect(bench.made[0].stops == 1)
        #expect(await bench.press() === bench.made[1])
    }

    @Test func aPressWhileOpeningThrowsItAway() async {
        bench.configure = { $0.holdsOpening = true }
        let first = Task { await bench.prepare() }
        await bench.until { bench.made.first?.isOpening == true }
        #expect(await bench.press() == nil)
        bench.made[0].finishOpening()
        await first.value
        #expect(bench.made[0].stops == 1 && bench.made[0].starts == 0)
        #expect(await bench.press() == nil)
    }

    @Test func oneAtATime() async {
        bench.configure = { $0.holdsOpening = true }
        let first = Task { await bench.prepare() }
        await bench.until { bench.made.first?.isOpening == true }
        await bench.prepare()
        #expect(bench.made.count == 1)
        bench.made[0].finishOpening()
        await first.value
        await bench.prepare()
        #expect(bench.made.count == 1)
    }

    @Test func configurationChangeCountsForTheWaitingEngineOnly() async {
        await bench.prepare()
        bench.center.post(name: .AVAudioEngineConfigurationChange, object: NSObject())
        await bench.settle()
        #expect(bench.made.count == 1 && bench.made[0].stops == 0)
        bench.center.post(name: .AVAudioEngineConfigurationChange, object: bench.made[0].engine)
        await bench.until { bench.made.count == 2 && bench.made[1].opened }
        #expect(bench.made[0].stops == 1)
    }

    /// If opening an engine posts a configuration change by itself, remaking must come to an end.
    @Test func remakingEnds() async {
        bench.configure = { [bench] microphone in
            Task {
                await bench.until { microphone.opened }
                bench.center.post(name: .AVAudioEngineConfigurationChange, object: microphone.engine)
            }
        }
        await bench.prepare()
        await bench.until { bench.made.count == SpareMicrophone.remakeLimit + 1 && bench.made.last?.stops == 1 }
        await bench.settle()
        #expect(bench.made.count == SpareMicrophone.remakeLimit + 1)
        #expect(await bench.press() == nil)
        // A press starts the count again.
        bench.configure = { _ in }
        await bench.prepare()
        #expect(await bench.press() === bench.made.last)
    }

    @Test func aBurstOfChangesMakesOneSpare() async {
        await bench.prepare()
        for _ in 0..<4 { bench.center.post(name: AVCaptureDevice.wasConnectedNotification, object: nil) }
        await bench.until { bench.made.count == 2 }
        await bench.settle()
        #expect(bench.invalidations == 1 && bench.made.count == 2)
    }

    @Test func droppedBeforeSleepAndRemadeAfter() async {
        await bench.prepare()
        bench.workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        await bench.until { bench.made[0].stops == 1 }
        await bench.settle()
        #expect(bench.made.count == 1)
        bench.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        await bench.until { bench.made.count == 2 && bench.made[1].opened }
    }
}
