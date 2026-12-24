import AppKit
import AVFoundation
import os

/// The next dictation's microphone, opened but not started. Opening takes 30-350 ms of a press and
/// is the step that can hang (see `EngineSource.openLimit`), so it is done while idle. Only
/// `start(_:)`, at a press, may start one: starting turns the recording indicator on.
///
/// NOT YET RUN ON A REAL MICROPHONE.
final class SpareMicrophone {
    private var source: (any SpareSource)?
    private var choice = ""
    /// Incremented when the spare changes hands or the devices change, so an opening that began
    /// before is thrown away when it finishes.
    private var generation: UInt64 = 0
    /// The generation being opened.
    private var opening: UInt64?
    private var remake: Task<Void, Never>?
    private var remakesLeft = remakeLimit
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private let center: NotificationCenter
    private let workspace: NotificationCenter
    private let settle: Duration
    /// Asks for a new spare after the audio devices changed.
    var onInvalidated: (() -> Void)?

    /// Remakes without a press or a wake in between. An engine's own setup may count as a
    /// configuration change, which must not go round for ever.
    static let remakeLimit = 5
    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "audio")

    /// `settle`: devices come and go in bursts; the new spare waits for this much quiet.
    init(center: NotificationCenter = .default, workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
         settle: Duration = .seconds(1)) {
        (self.center, self.workspace, self.settle) = (center, workspace, settle)
    }

    isolated deinit { for (center, observer) in observers { center.removeObserver(observer) } }

    func prepare(_ make: () -> any SpareSource) async {
        // The system input may follow Bluetooth headphones around: leave those alone until a press.
        guard Microphone.choice != Microphone.systemDefault, !EngineSource.hasStuckOpening else { return }
        guard source == nil, opening != generation else { return }
        observe()
        let (gen, choice) = (generation, Microphone.choice)
        opening = gen
        defer { if opening == gen { opening = nil } }
        let made = make()
        do {
            try await made.open()
        } catch {
            Self.log.error("no spare microphone: \(error, privacy: .public)")
            return
        }
        guard gen == generation else { return await made.stop() }
        source = made
        self.choice = choice
    }

    /// Starts the spare with `begin`. Nil if there is none or it doesn't start, whatever the
    /// reason: the caller then opens a fresh microphone, whose failure is the one that counts.
    func start(_ begin: (any SpareSource) async throws -> any AudioSource) async -> (any AudioSource)? {
        guard let ready = take() else { return nil }
        do {
            return try await begin(ready)
        } catch {
            Self.log.error("the spare microphone didn't start (\(error, privacy: .public)); opening a fresh one")
            return nil
        }
    }

    /// The opened microphone, if the settings still ask for it.
    private func take() -> (any SpareSource)? {
        let ready = source
        source = nil
        release()
        remakesLeft = Self.remakeLimit
        guard let ready else { return nil }
        guard choice == Microphone.choice, ready.isOpen else {
            Task { await ready.stop() }
            return nil
        }
        return ready
    }

    /// Drops the spare, one still being opened and one still to be remade.
    func release() {
        generation &+= 1
        remake?.cancel()
        remake = nil
        if let source { Task { await source.stop() } }
        source = nil
    }

    private func invalidate(_ reason: String) {
        release()
        guard remakesLeft > 0 else {
            Self.log.notice("spare microphone dropped (\(reason, privacy: .public)); none until the next press")
            return
        }
        remakesLeft -= 1
        Self.log.notice("spare microphone dropped (\(reason, privacy: .public)); making another")
        remake = Task { [weak self, settle] in
            guard (try? await Task.sleep(for: settle)) != nil, let self, !Task.isCancelled else { return }
            self.remake = nil
            self.onInvalidated?()
        }
    }

    private func observe() {
        guard observers.isEmpty else { return }
        func on(_ name: Notification.Name, from center: NotificationCenter,
                _ action: @escaping @MainActor @Sendable (SpareMicrophone, ObjectIdentifier?) -> Void) {
            let observer = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                // Only the identity leaves this closure: an engine must not be freed on the queue
                // that posts its configuration change (AVAudioEngine.h).
                let poster = (note.object as AnyObject?).map { ObjectIdentifier($0) }
                Task { @MainActor in if let self { action(self, poster) } }
            }
            observers.append((center, observer))
        }
        on(AVCaptureDevice.wasConnectedNotification, from: center) { spare, _ in spare.invalidate("device connected") }
        on(AVCaptureDevice.wasDisconnectedNotification, from: center) { spare, _ in spare.invalidate("device disconnected") }
        // The output device or a sample rate changed. Not for one still being opened, whose own setup may post this.
        on(.AVAudioEngineConfigurationChange, from: center) { spare, engine in
            if let source = spare.source, source.engineID == engine { spare.invalidate("configuration changed") }
        }
        // Dropped before sleep, so that a press right after waking can't get an engine from before.
        on(NSWorkspace.willSleepNotification, from: workspace) { spare, _ in spare.release() }
        on(NSWorkspace.didWakeNotification, from: workspace) { spare, _ in
            spare.remakesLeft = Self.remakeLimit
            spare.invalidate("woke")
        }
    }
}
