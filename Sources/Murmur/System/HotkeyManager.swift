import AppKit
import Carbon.HIToolbox
import os

/// A key plus Carbon modifier flags, persisted in UserDefaults.
struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    static let `default` = Shortcut(keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(optionKey))
    static let globe = Shortcut(keyCode: UInt32(kVK_Function), modifiers: 0)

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
        case kVK_Function: return "fn / Globe"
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

    var restriction: String? {
        if self == .globe { return nil }
        if keyCode == kVK_Function { return "Use fn on its own for Hold to talk." }
        let code = Int(keyCode)
        let flags = eventFlags.subtracting(.maskShift)
        if flags.isEmpty && !Self.isFunctionKey(code) { return "Include ⌃, ⌥ or ⌘, or use an F-key." }
        if [kVK_Escape, kVK_Delete, kVK_ForwardDelete].contains(code) {
            return "Escape and Delete are used while dictating."
        }
        if code == kVK_Tab || (flags == .maskCommand && [kVK_ANSI_Q, kVK_ANSI_W, kVK_Space].contains(code)) {
            return "That shortcut is reserved for macOS."
        }
        if flags == .maskCommand || flags == .maskControl {
            let editing = [kVK_ANSI_A, kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z]
            if editing.contains(code) || ["a", "c", "v", "x", "y", "z"].contains(Self.keyName(keyCode).lowercased()) {
                return "Choose a shortcut that isn’t used for editing."
            }
        }
        return nil
    }

    func allowed(for command: ShortcutCommand) -> Bool {
        restriction == nil && (self != .globe || command == .hold)
    }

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

enum ShortcutCommand: UInt32, CaseIterable {
    case hold = 1, toggle = 5, paste, history, cancel

    var key: String { self == .hold ? "hotkey" : "hotkey.\(self)" }
    var initial: Shortcut? { self == .hold ? .default : nil }
    var title: String {
        switch self {
        case .hold: "Hold to talk"
        case .toggle: "Start or finish hands-free"
        case .paste: "Paste last dictation"
        case .history: "Open history"
        case .cancel: "Cancel dictation"
        }
    }
}

/// Global key combinations via Carbon `RegisterEventHotKey`, which needs no
/// permission. Verified on macOS 27 in M2: Option-only combos fire, with both pressed
/// and released events.
@Observable
final class HotkeyManager {
    private let defaults: UserDefaults
    private var bindings: [ShortcutCommand: Shortcut] = [:]
    var shortcut: Shortcut { bindings[.hold] ?? .default }
    func binding(for command: ShortcutCommand) -> Shortcut? { bindings[command] }
    private(set) var unavailable: Set<ShortcutCommand> = []
    private var gesture = TalkGesture()
    var handsFree: Bool { gesture.handsFree }
    static let handsFreeKey = "handsFreeShortcuts"
    static var handsFreeShortcuts: Bool {
        MurmurPreferences.shared.object(forKey: handsFreeKey) as? Bool ?? true
    }
    private(set) var registrationStatus: OSStatus?
    /// While Murmur deletes words, ⌫ must reach the app instead of starting over.
    @ObservationIgnored private var cancelKeySuspensions = 0

    @ObservationIgnored var onPress: (() -> Bool)?
    @ObservationIgnored var onRelease: (() -> Void)?
    @ObservationIgnored var onCancel: (() -> Void)?
    /// ⌫ while held: throw away what's been said and keep listening.
    @ObservationIgnored var onRestart: (() -> Void)?

    @ObservationIgnored var onPaste: ((CGEventFlags) -> Void)?
    @ObservationIgnored var onHistory: (() -> Void)?
    @ObservationIgnored private var registered: [ShortcutCommand: EventHotKeyRef] = [:]
    @ObservationIgnored private var globeMonitors: [Any] = []
    @ObservationIgnored private var pressedCommands: Set<ShortcutCommand> = []
    @ObservationIgnored private var cancelRefs: [EventHotKeyRef] = []
    @ObservationIgnored private var handlerRef: EventHandlerRef?
    @ObservationIgnored private var releaseWatchdog: Task<Void, Never>?
    @ObservationIgnored private var durationLimit: Task<Void, Never>?
    @ObservationIgnored var onHandsFree: ((Bool) -> Void)?
    private(set) var isEnabled = true
    private var recordingShortcut = false

    private static let signature: OSType = 0x4D524D52 // 'MRMR'
    private static let cancelID: UInt32 = 2
    private static let restartID: UInt32 = 3
    private static let lockID: UInt32 = 4
    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "hotkey")

    var displayName: String { shortcut.displayName }
    var isRegistered: Bool { registrationStatus == noErr }

    init(defaults: UserDefaults = MurmurPreferences.shared) {
        self.defaults = defaults
        for command in ShortcutCommand.allCases {
            if let data = defaults.data(forKey: command.key),
               let saved = try? JSONDecoder().decode(Shortcut.self, from: data),
               saved.allowed(for: command), !bindings.values.contains(saved) {
                bindings[command] = saved
            } else {
                bindings[command] = command.initial
            }
        }
    }

    func register() {
        guard isEnabled, !recordingShortcut else { return }
        installHandlerIfNeeded()
        guard handlerRef != nil else { return }
        for (command, key) in bindings where registered[command] == nil && command != .cancel {
            if key == .globe {
                if listenForGlobe() {
                    registrationStatus = noErr
                    unavailable.remove(.hold)
                } else {
                    registrationStatus = OSStatus(eventNotHandledErr)
                    unavailable.insert(.hold)
                }
                continue
            }
            let id = EventHotKeyID(signature: Self.signature, id: command.rawValue)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(key.keyCode, key.modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if command == .hold { registrationStatus = status }
            if status == noErr, let ref {
                registered[command] = ref
                unavailable.remove(command)
                Self.log.notice("registered \(key.displayName, privacy: .public)")
            } else {
                unavailable.insert(command)
                Self.log.error("RegisterEventHotKey \(key.displayName, privacy: .public) failed: \(status)")
            }
        }
    }

    // Fn is a modifier. Observe only changes to modifiers, without consuming macOS key events.
    static func globeEvent(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> TalkGesture.Event? {
        guard keyCode == kVK_Function else { return nil }
        guard flags.contains(.function) else { return .release }
        return flags.intersection([.control, .option, .command, .shift]).isEmpty ? .press : nil
    }

    private func listenForGlobe() -> Bool {
        guard globeMonitors.isEmpty else { return true }
        guard AXIsProcessTrusted() else { return false }
        let handle: (NSEvent) -> Void = { [weak self] event in
            guard let self, self.isEnabled, !self.recordingShortcut, self.shortcut == .globe,
                  let action = Self.globeEvent(keyCode: event.keyCode, flags: event.modifierFlags) else { return }
            self.send(action)
        }
        guard let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handle) else { return false }
        guard let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { event in
            handle(event)
            return event
        }) else {
            NSEvent.removeMonitor(global)
            return false
        }
        globeMonitors = [global, local]
        return true
    }

    /// Switches to a new shortcut. Returns false (keeping the old one) if it can't be
    /// registered, e.g. because another app already owns it.
    @discardableResult
    func change(to new: Shortcut?, for command: ShortcutCommand = .hold) -> Bool {
        guard isEnabled, !gesture.recording, new?.allowed(for: command) ?? (command != .hold),
              !bindings.contains(where: { $0.key != command && $0.value == new }) else { return false }
        if let new, command == .cancel {
            let id = EventHotKeyID(signature: Self.signature, id: Self.cancelID)
            var ref: EventHotKeyRef?
            guard RegisterEventHotKey(new.keyCode, new.modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr,
                  let ref else { return false }
            UnregisterEventHotKey(ref)
        }
        recordingShortcut = false
        let old = bindings[command]
        unregisterMain()
        bindings[command] = new
        register()
        guard command == .cancel || new == nil || (command == .hold ? isRegistered : registered[command] != nil) else {
            bindings[command] = old
            unavailable.remove(command)
            register()
            return false
        }
        if let new { defaults.set(try? JSONEncoder().encode(new), forKey: command.key) }
        else { defaults.removeObject(forKey: command.key) }
        return true
    }

    /// Esc is active throughout recording. Keep Delete and Space available for ordinary
    /// typing as soon as hands-free mode starts.
    private func updateCancelKeys() {
        cancelRefs.forEach { UnregisterEventHotKey($0) }
        cancelRefs.removeAll()
        guard gesture.recording else { return }
        if let key = bindings[.cancel] {
            let id = EventHotKeyID(signature: Self.signature, id: Self.cancelID)
            var ref: EventHotKeyRef?
            if RegisterEventHotKey(key.keyCode, key.modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                cancelRefs.append(ref)
                unavailable.remove(.cancel)
            } else {
                unavailable.insert(.cancel)
            }
        }
        var keys = [(kVK_Escape, Self.cancelID)]
        if !handsFree {
            if cancelKeySuspensions == 0 { keys.append((kVK_Delete, Self.restartID)) }
            if Self.handsFreeShortcuts && shortcut.keyCode != UInt32(kVK_Space) {
                keys.append((kVK_Space, Self.lockID))
            }
        }
        for (key, hotkeyID) in keys {
            let held = shortcut == .globe ? UInt32(kEventKeyModifierFnMask) : shortcut.modifiers
            for modifiers in Set([0, held]) {
                var ref: EventHotKeyRef?
                let id = EventHotKeyID(signature: Self.signature, id: hotkeyID)
                if RegisterEventHotKey(UInt32(key), modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                    cancelRefs.append(ref)
                }
            }
        }
    }

    /// Temporarily unregister ⌫ while a correction is in flight.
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
        globeMonitors.forEach { NSEvent.removeMonitor($0) }
        globeMonitors.removeAll()
        for key in registered.values { UnregisterEventHotKey(key) }
        registered.removeAll()
        pressedCommands.removeAll()
        unavailable.removeAll()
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
        let globe = shortcut == .globe
        func isDown() -> Bool {
            globe ? CGEventSource.flagsState(.combinedSessionState).contains(.maskSecondaryFn)
                  : CGEventSource.keyState(.combinedSessionState, key: keyCode)
        }
        var sawDown = globe || isDown()
        var consecutiveUp = 0
        releaseWatchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, !Task.isCancelled, self.gesture.keyDown else { return }
                if isDown() {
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
        guard isEnabled, !recordingShortcut else { return }
        if let command = ShortcutCommand(rawValue: id), let key = bindings[command] {
            if command == .hold { return send(pressed ? .press : .release) }
            guard pressed else { pressedCommands.remove(command); return }
            guard pressedCommands.insert(command).inserted else { return }
            switch command {
            case .toggle: send(.toggle)
            case .paste: if !gesture.recording { onPaste?(key.eventFlags) }
            case .history: if !gesture.recording { onHistory?() }
            case .cancel, .hold: break
            }
            return
        }
        switch (id, pressed) {
        case (Self.cancelID, true): send(.cancel)
        case (Self.lockID, true): send(.lock)
        case (Self.restartID, true):
            if gesture.recording && !handsFree { onRestart?() }
        default: break
        }
    }
}
