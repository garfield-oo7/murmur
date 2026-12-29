import AppKit
import SwiftUI

/// Everything the app owns.
@Observable
final class AppModel {
    let permissions = Permissions()
    let speechModel = SpeechModel()
    let hotkey = HotkeyManager()
    let dictation: DictationController
    let embedded: Bool
    let launchAtLogin = LaunchAtLogin()
    @ObservationIgnored private(set) lazy var status = StatusBroadcaster(dictation: dictation)

    // An AppKit-owned window rather than a SwiftUI `Window` scene: a menu bar app
    // launched in the background doesn't reliably get scene windows on screen.
    @ObservationIgnored private var setupWindow: NSWindow?
    @ObservationIgnored private var settingsWindow: NSWindow?
    @ObservationIgnored private var historyWindow: NSWindow?

    init(embedded: Bool = false, history: DictationHistory = DictationHistory()) {
        self.embedded = embedded
        dictation = DictationController(embedded: embedded, history: history)
        hotkey.onPress = { [dictation, weak hotkey] in dictation.keyDown(holding: hotkey?.shortcut.eventFlags ?? []) }
        hotkey.onRelease = { [dictation] in dictation.keyUp() }
        hotkey.onCancel = { [dictation] in dictation.cancel() }
        hotkey.onRestart = { [dictation] in dictation.restart() }
        hotkey.onHandsFree = { [dictation] enabled in dictation.pill.setHandsFree(enabled) }
        hotkey.onPaste = { [dictation] flags in dictation.pasteLast(holding: flags) }
        hotkey.onHistory = { [weak self] in
            if self?.dictation.state == .idle { self?.showHistory() }
        }
        dictation.pill.onFinish = { [weak hotkey] in hotkey?.send(.finish) }
        dictation.pill.onCancel = { [weak hotkey] in hotkey?.send(.cancel) }
        dictation.onIdle = { [weak hotkey] in hotkey?.send(.stopped) }
        dictation.suspendCancelKeys = { [weak hotkey] in hotkey?.suspendCancelKeys($0) }
        dictation.onError = { [weak self] error in
            switch error {
            case .microphoneNotAllowed, .modelNotInstalled, .accessibilityNotAllowed: self?.showSetup()
            case .noMicrophone, .microphoneStuck: break
            }
        }
    }

    func shutDown() {
        hotkey.stop()
        dictation.setSuspended(true)
        setupWindow?.close()
        settingsWindow?.close()
        historyWindow?.close()
        setupWindow = nil
        settingsWindow = nil
        historyWindow = nil
    }

    func showSetup() {
        if setupWindow == nil {
            let window = Self.makeWindow(SetupView(model: self), title: "Set Up Murmur")
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            setupWindow = window
        }
        NSApp.activate()
        setupWindow?.makeKeyAndOrderFront(nil)
    }

    func showSettings() {
        if settingsWindow == nil {
            settingsWindow = Self.makeWindow(SettingsView(model: self), title: "Murmur Settings")
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func showHistory() {
        if historyWindow == nil {
            historyWindow = Self.makeWindow(HistoryView(history: dictation.history), title: "Dictation History")
            historyWindow?.styleMask.insert(.resizable)
        }
        NSApp.activate()
        historyWindow?.makeKeyAndOrderFront(nil)
    }

    private static func makeWindow(_ view: some View, title: String) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view.defaultAppStorage(MurmurPreferences.shared)))
        window.title = title
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }

    func closeSetup() {
        setupWindow?.close()
    }
}
