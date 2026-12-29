import AppKit
import Carbon.HIToolbox
import os

/// A key plus Carbon modifier flags, persisted in UserDefaults.
struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    static let `default` = Shortcut(keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(optionKey))

    var displayName: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + Self.keyName(keyCode)
    }

    /// Name of the key in the current keyboard layout (e.g. "D"), or a fixed name for
    /// non-character keys.
    static func keyName(_ keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Escape: return "⎋"
        case kVK_Delete: return "⌫"
        default:
            if let name = fKeys[Int(keyCode)] { return name }
        }
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return "#\(keyCode)"
        }
        let layout = unsafeBitCast(data, to: CFData.self)
        var deadKeys: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = CFDataGetBytePtr(layout).withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) {
            UCKeyTranslate($0, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                           OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return "#\(keyCode)" }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }

    static func isFunctionKey(_ keyCode: Int) -> Bool { fKeys[keyCode] != nil }

    /// The modifiers as event flags, for checking which keys are still held.
    var eventFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.maskShift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
        return flags
    }

    private static let fKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    /// Carbon modifier mask from AppKit flags.
    init(keyCode: UInt32, flags: NSEvent.ModifierFlags) {
        var m: UInt32 = 0
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        self.init(keyCode: keyCode, modifiers: m)
    }

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}

/// Global hold-to-talk hotkey via Carbon `RegisterEventHotKey`, which needs no
/// permission. Verified on macOS 27 in M2: Option-only combos fire, with both pressed
/// and released events.
@Observable
final class HotkeyManager {
    private(set) var shortcut: Shortcut
    private var gesture = TalkGesture()
    var handsFree: Bool { gesture.handsFree }
    static let handsFreeKey = "handsFreeShortcuts"
    static var handsFreeShortcuts: Bool {
        MurmurPreferences.shared.object(forKey: handsFreeKey) as? Bool ?? true
    }
    private(set) var registrationStatus: OSStatus?
    /// Murmur's deletes in flight. While it deletes words it typed with ⌫, the ⌫ and Esc
    /// hotkeys are off, so its own ⌫ reaches the app instead of starting over.
    @ObservationIgnored private var cancelKeySuspensions = 0

    @ObservationIgnored var onPress: (() -> Bool)?
    @ObservationIgnored var onRelease: (() -> Void)?
    @ObservationIgnored var onCancel: (() -> Void)?
    /// ⌫ while held: throw away what's been said and keep listening.
    @ObservationIgnored var onRestart: (() -> Void)?

    @ObservationIgnored private var hotKeyRef: EventHotKeyRef?
    @ObservationIgnored private var cancelRefs: [EventHotKeyRef] = []
    @ObservationIgnored private var handlerRef: EventHandlerRef?
    @ObservationIgnored private var releaseWatchdog: Task<Void, Never>?
    @ObservationIgnored private var durationLimit: Task<Void, Never>?
    @ObservationIgnored var onHandsFree: ((Bool) -> Void)?
    private(set) var isEnabled = true
    private var recordingShortcut = false

    private static let signature: OSType = 0x4D524D52 // 'MRMR'
    private static let mainID: UInt32 = 1
    private static let cancelID: UInt32 = 2
    private static let restartID: UInt32 = 3
    private static let lockID: UInt32 = 4
    private static let defaultsKey = "hotkey"
    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "hotkey")

    var displayName: String { shortcut.displayName }
    var isRegistered: Bool { registrationStatus == noErr }

    init() {
        if let data = MurmurPreferences.shared.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(Shortcut.self, from: data) {
            shortcut = saved
        } else {
            shortcut = .default
        }
    }

    func register() {
        guard isEnabled, !recordingShortcut else { return }
        installHandlerIfNeeded()
        guard handlerRef != nil, hotKeyRef == nil else { return }
        let id = EventHotKeyID(signature: Self.signature, id: Self.mainID)
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
        registrationStatus = status
        if status == noErr {
            Self.log.notice("registered \(self.displayName, privacy: .public)")
        } else {
            hotKeyRef = nil
            Self.log.error("RegisterEventHotKey \(self.displayName, privacy: .public) failed: \(status)")
        }
    }

    /// Switches to a new shortcut. Returns false (keeping the old one) if it can't be
    /// registered, e.g. because another app already owns it.
    @discardableResult
    func change(to new: Shortcut) -> Bool {
        guard isEnabled else { return false }
        recordingShortcut = false
        let old = shortcut
        unregisterMain()
        shortcut = new
        register()
        guard isRegistered else {
            shortcut = old
            register()
            return false
        }
        MurmurPreferences.shared.set(try? JSONEncoder().encode(new), forKey: Self.defaultsKey)
        return true
    }

    /// Esc is active throughout recording. Keep Delete and Space available for ordinary
    /// typing as soon as hands-free mode starts.
    private func updateCancelKeys() {
        cancelRefs.forEach { UnregisterEventHotKey($0) }
        cancelRefs.removeAll()
        guard gesture.recording else { return }
        var keys = [(kVK_Escape, Self.cancelID)]
        if !handsFree {
            if cancelKeySuspensions == 0 { keys.append((kVK_Delete, Self.restartID)) }
            if Self.handsFreeShortcuts && shortcut.keyCode != UInt32(kVK_Space) {
                keys.append((kVK_Space, Self.lockID))
            }
        }
        for (key, hotkeyID) in keys {
            for modifiers in Set([0, shortcut.modifiers]) {
                var ref: EventHotKeyRef?
                let id = EventHotKeyID(signature: Self.signature, id: hotkeyID)
                if RegisterEventHotKey(UInt32(key), modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                    cancelRefs.append(ref)
                }
            }
        }
    }

    /// Turns the ⌫ and Esc hotkeys off (true) or back on (false) for one delete.
    func suspendCancelKeys(_ suspend: Bool) {
        cancelKeySuspensions = max(0, cancelKeySuspensions + (suspend ? 1 : -1))
        updateCancelKeys()
    }

    /// Temporarily releases the shortcut, e.g. while recording a new one in Settings so
    /// pressing the current combo doesn't start a dictation.
    func suspend() { recordingShortcut = true; unregisterMain() }
    func resume() { recordingShortcut = false; register() }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if enabled { register() } else { unregisterMain() }
    }

    func stop() {
        setEnabled(false)
        if let handlerRef { RemoveEventHandler(handlerRef) }
        handlerRef = nil
    }

    isolated deinit { stop() }

    private func unregisterMain() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        registrationStatus = nil
        send(.cancel)
        gesture = TalkGesture()
        releaseWatchdog?.cancel()
        releaseWatchdog = nil
    }

    func send(_ event: TalkGesture.Event) {
        if !isEnabled && (event == .press || event == .toggle) { return }
        let previous = gesture
        let action = gesture.handle(event, shortcuts: Self.handsFreeShortcuts)
        if action == .start && onPress?() != true { _ = gesture.handle(.stopped) }
        if previous.keyDown != gesture.keyDown {
            if gesture.keyDown { startReleaseWatchdog() } else {
                releaseWatchdog?.cancel()
                releaseWatchdog = nil
            }
        }
        if previous.handsFree != gesture.handsFree { onHandsFree?(handsFree) }
        if previous.recording != gesture.recording || previous.handsFree != handsFree { updateCancelKeys() }
        if previous.recording != gesture.recording {
            durationLimit?.cancel()
            if gesture.recording {
                durationLimit = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(20 * 60))
                    if !Task.isCancelled { self?.send(.finish) }
                }
            }
        }
        if action == .finish { onRelease?() }
        if action == .cancel { onCancel?() }
    }

    /// Fallback release detector for when Secure Event Input (password fields, secure
    /// terminals) or a window-server hiccup swallows Carbon's `kEventHotKeyReleased`.
    /// Only triggers once the physical key has been observed down and then stays up for two
    /// consecutive polls, so it never cuts off a real hold even if `keyState` never saw down.
    private func startReleaseWatchdog() {
        releaseWatchdog?.cancel()
        let keyCode = CGKeyCode(shortcut.keyCode)
        var sawDown = CGEventSource.keyState(.combinedSessionState, key: keyCode)
        var consecutiveUp = 0
        releaseWatchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, !Task.isCancelled, self.gesture.keyDown else { return }
                if CGEventSource.keyState(.combinedSessionState, key: keyCode) {
                    sawDown = true
                    consecutiveUp = 0
                } else {
                    consecutiveUp += 1
                    if sawDown && consecutiveUp >= 2 {
                        Self.log.notice("hotkey release missed (physical key up); synthesizing release")
                        self.send(.release)
                        return
                    }
                }
            }
        }
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        // The handler is a C function pointer and can't capture, so `self` travels as userData.
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard id.signature == HotkeyManager.signature else { return OSStatus(eventNotHandledErr) }
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            // Carbon delivers application-target events on the main thread.
            MainActor.assumeIsolated {
                Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue().handle(id: id.id, pressed: pressed)
            }
            return noErr
        }, specs.count, &specs, Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
        if status != noErr {
            registrationStatus = status
            Self.log.error("InstallEventHandler failed: \(status)")
        }
    }

    private func handle(id: UInt32, pressed: Bool) {
        switch (id, pressed) {
        case (Self.mainID, _): send(pressed ? .press : .release)
        case (Self.cancelID, true): send(.cancel)
        case (Self.lockID, true): send(.lock)
        case (Self.restartID, true):
            if gesture.recording && !handsFree { onRestart?() }
        default: break
        }
    }
}
