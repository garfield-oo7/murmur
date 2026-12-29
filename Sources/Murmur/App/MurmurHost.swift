import AppKit
import MurmurCore
import SwiftUI

nonisolated enum MurmurPreferences {
    static let bundleID = "io.github.garfield-oo7.Murmur"
    // UserDefaults is thread-safe. The audio meter also reads the sensitivity off the main actor.
    nonisolated(unsafe) static let shared: UserDefaults = {
        guard let id = Bundle.main.bundleIdentifier, id != bundleID else { return .standard }
        return UserDefaults(suiteName: bundleID) ?? .standard
    }()
}

/// The standalone app and any embedding app contend for one session, even with different shortcuts.
/// The OS releases the lock if the owning process quits unexpectedly.
nonisolated final class DictationOwnership {
    private let fd: Int32

    init?(directory: URL = HistoryFile.defaultURL.deletingLastPathComponent()) {
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { return nil }
        let descriptor = open(directory.appending(path: "Dictation.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); return nil }
        fd = descriptor
    }

    deinit { close(fd) }
}

/// An opt-in voice typing session for a Mac app. No status item, login item, or app delegate is installed.
@MainActor @Observable
public final class MurmurHost {
    private var model: AppModel?
    @ObservationIgnored private var ownership: DictationOwnership?
    private var meetingActive = false
    private var startupFailure: String?

    public var unavailableReason: String? {
        guard let model else { return startupFailure }
        if meetingActive { return "Voice typing is paused during meetings." }
        return model.hotkey.isRegistered ? nil : "Shortcut unavailable. Choose another shortcut in Voice Typing."
    }

    public init() {}

    public var isRunning: Bool { model != nil }
    public var isDictating: Bool { model.map { $0.dictation.state != .idle } ?? false }

    @discardableResult public func start() -> Bool {
        guard model == nil else { return true }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: MurmurPreferences.bundleID).isEmpty else {
            startupFailure = "Quit standalone Murmur before enabling voice typing here."
            return false
        }
        guard let lease = DictationOwnership() else {
            startupFailure = "Murmur couldn’t claim the dictation session. Check for another running copy."
            return false
        }
        ownership = lease
        LiveTyper.migrate()
        let model = AppModel(embedded: true)
        self.model = model
        startupFailure = nil
        setMeetingActive(meetingActive)
        return true
    }

    public func setMeetingActive(_ active: Bool) {
        meetingActive = active
        guard let model else { return }
        LocalSpeech.shared.prepare(active ? nil : TranscriptionEngine.Kind.current.localModel)
        model.dictation.setSuspended(active)
        model.hotkey.setEnabled(!active)
    }

    public func stop() {
        if model != nil { LocalSpeech.shared.prepare(nil) }
        model?.shutDown()
        model = nil
        ownership = nil
        startupFailure = nil
    }

    isolated deinit { stop() }

    public var menuContent: AnyView {
        guard let model, !meetingActive else { return inactiveView }
        return AnyView(MenuContent(model: model).defaultAppStorage(MurmurPreferences.shared))
    }

    public var settingsContent: AnyView {
        guard let model else { return inactiveView }
        return AnyView(SettingsView(model: model, inline: true).defaultAppStorage(MurmurPreferences.shared))
    }

    private var inactiveView: AnyView {
        AnyView(Text(unavailableReason ?? "Voice typing is off.").foregroundStyle(.secondary))
    }

    public func showHistory() { model?.showHistory() }
}
