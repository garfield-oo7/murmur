import AppKit
import AVFoundation
import os
import Speech

/// The next dictation's microphone, opened but not started. Opening takes 30-350 ms of a press and
/// is the step that can hang (see `EngineSource.openLimit`), so it is done while idle.
///
/// NOT YET RUN ON A REAL MICROPHONE.
final class SpareMicrophone {
    private var source: EngineSource?
    private var choice = ""
    private var observers: [any NSObjectProtocol] = []
    private var generation: UInt64 = 0
    /// Remakes the spare after the audio devices changed.
    var onInvalidated: (() -> Void)?
    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "audio")

    func prepare(format: AVAudioFormat?, module: any SpeechModule, meter: LevelMeter) async {
        guard let format, source == nil else { return }
        // The system input may follow Bluetooth headphones around: leave those alone until a press.
        guard Microphone.choice != Microphone.systemDefault, !EngineSource.hasStuckOpening else { return }
        observe()
        let gen = generation
        let made = EngineSource(module: module, format: format, meter: meter)
        let choice = Microphone.choice
        do {
            try await made.open()
        } catch {
            Self.log.error("no spare microphone: \(error, privacy: .public)")
            return
        }
        guard gen == generation, source == nil else { return await made.stop() }
        source = made
        self.choice = choice
    }

    /// The opened microphone, if the settings still ask for it.
    func take() -> EngineSource? {
        generation &+= 1
        guard let source else { return nil }
        self.source = nil
        guard choice == Microphone.choice, source.isOpen else {
            Task { await source.stop() }
            return nil
        }
        return source
    }

    func release() {
        generation &+= 1
        if let source { Task { await source.stop() } }
        source = nil
    }

    private func observe() {
        guard observers.isEmpty else { return }
        let stale: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in
                guard let self, self.source != nil else { return }
                self.release()
                self.onInvalidated?()
            }
        }
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil, using: stale))
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                                           queue: nil, using: stale))
    }
}
