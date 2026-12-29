import Carbon.HIToolbox
import SwiftUI

struct ShortcutSettings: View {
    let hotkey: HotkeyManager
    @Environment(\.dismiss) private var dismiss
    @State private var recording: ShortcutCommand?
    @State private var monitor: Any?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Keyboard shortcuts").font(.title2.weight(.semibold))
            Text("Choose a shortcut to change it. Escape always cancels a dictation.")
                .foregroundStyle(.secondary)
            SettingsGroup {
                ForEach(ShortcutCommand.allCases, id: \.self) { command in
                    if command != .hold { Divider() }
                    row(command)
                }
            }
            .disabled(!hotkey.isEnabled)
            HStack(spacing: 12) {
                Text("For fn / Globe, set its action to Do Nothing in System Settings → Keyboard and turn off other apps’ fn shortcuts.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if hotkey.shortcut != .globe {
                    Button("Use fn / Globe") {
                        if AXIsProcessTrusted() { apply(.globe, to: .hold) }
                        else { message = "Allow Accessibility to use fn / Globe." }
                    }
                    .disabled(!hotkey.isEnabled || recording != nil)
                }
            }
            HStack {
                if !hotkey.isEnabled {
                    Text("Shortcuts are paused during meetings.").foregroundStyle(.secondary)
                } else if let message {
                    Text(message).foregroundStyle(.red)
                } else {
                    Text(recording == nil ? "Extra shortcuts are optional." : "Press Escape to stop recording.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .font(.callout)
        }
        .padding(24)
        .frame(width: 486)
        .background(Color(nsColor: .windowBackgroundColor))
        .onDisappear(perform: stop)
        .onChange(of: hotkey.isEnabled) { if !hotkey.isEnabled { stop() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stop() }
    }

    private func row(_ command: ShortcutCommand) -> some View {
        let key = hotkey.binding(for: command)
        let active = recording == command
        return HStack(spacing: 12) {
            Text(command.title)
            if hotkey.unavailable.contains(command) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    .help("Shortcut unavailable")
            }
            Spacer()
            if key != command.initial && !active {
                Button(command == .hold ? "Reset" : "Remove") { apply(command.initial, to: command) }
                    .buttonStyle(.borderless)
            }
            Button {
                active ? stop() : start(command)
            } label: {
                Text(active ? "Press keys…" : key?.displayName ?? "Add shortcut")
                    .frame(minWidth: 90)
            }
            .accessibilityLabel("\(command.title), \(active ? "listening for keys" : key?.displayName ?? "unassigned")")
        }
    }

    private func start(_ command: ShortcutCommand) {
        stop()
        message = nil
        recording = command
        hotkey.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard !event.isARepeat else { return nil }
            if event.keyCode == kVK_Escape {
                message = nil
                stop()
                return nil
            }
            let key = Shortcut(keyCode: UInt32(event.keyCode), flags: event.modifierFlags)
            if let restriction = key.restriction {
                message = restriction
                return nil
            }
            apply(key, to: command)
            return nil
        }
    }

    private func apply(_ key: Shortcut?, to command: ShortcutCommand) {
        message = nil
        if let key, let other = ShortcutCommand.allCases.first(where: { $0 != command && hotkey.binding(for: $0) == key }) {
            message = "Already assigned to \(other.title)."
        } else if !hotkey.change(to: key, for: command) {
            message = "That shortcut is unavailable. Choose another."
        }
        stop()
    }

    private func stop() {
        guard recording != nil else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        hotkey.resume()
    }
}
