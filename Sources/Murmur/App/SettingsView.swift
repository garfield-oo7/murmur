import AVFoundation
import Carbon.HIToolbox
import MurmurCore
import SwiftUI

struct SettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case typing = "Voice typing"
        case models = "Speech models"
        case writing = "Writing"
        case waveform = "Waveform"
        case history = "History"

        var id: Self { self }
        var symbol: String {
            switch self {
            case .typing: "keyboard"
            case .models: "cpu"
            case .writing: "textformat"
            case .waveform: "waveform"
            case .history: "clock.arrow.circlepath"
            }
        }
    }

    let model: AppModel
    var inline = false
    @State var page: Page = .typing
    @AppStorage("playSounds") private var playSounds = true
    @AppStorage(HotkeyManager.handsFreeKey) private var handsFree = true
    @AppStorage(LiveTyper.enabledKey) private var typesLive = true
    @AppStorage(Microphone.defaultsKey) private var microphone = Microphone.automatic
    @AppStorage(TextInserter.methodKey) private var insertionMethod = TextInserter.Method.paste.rawValue
    @AppStorage(TranscriptionEngine.Kind.key) private var engine = TranscriptionEngine.Kind.speech.rawValue
    @AppStorage(HindiTranslation.key) private var translateHindi = false
    @AppStorage(DictationHistory.enabledKey) private var keepHistory = true
    @AppStorage(DictationHistory.retentionKey) private var historyDays = 30
    @State private var confirmingClear = false

    var body: some View {
        Group {
            if inline {
                VStack(alignment: .leading, spacing: 14) {
                    Picker("Voice typing settings", selection: $page) {
                        ForEach(Page.allCases) { item in Label(item.rawValue, systemImage: item.symbol).tag(item) }
                    }
                    .labelsHidden()
                    panel
                }
                .padding(.vertical, 4)
            } else {
                HStack(spacing: 0) {
                    sidebar
                    Divider()
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(page.rawValue).font(.title2.weight(.semibold))
                            Spacer()
                            if model.dictation.isSuspended { Text("Paused during meeting").foregroundStyle(.secondary) }
                        }
                        .padding(.horizontal, 24).padding(.top, 21).padding(.bottom, 4)
                        ScrollView {
                            panel.padding(.horizontal, 24).padding(.vertical, 16)
                        }
                        .id(page)
                    }
                }
                .frame(width: 740, height: 590)
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .toggleStyle(SettingsSwitchStyle())
        .labeledContentStyle(SettingsRowStyle())
        .onAppear {
            model.permissions.refresh()
            if !model.embedded { model.launchAtLogin.refresh() }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 9) {
                Image(systemName: "waveform")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(Color(white: 0.13).gradient, in: .rect(cornerRadius: 9))
                Text("Murmur").font(.title3.weight(.semibold))
            }
            .padding(.leading, 9).padding(.bottom, 16)
            ForEach(Page.allCases) { item in
                Button { page = item } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.symbol)
                            .frame(width: 18)
                            .foregroundStyle(page == item ? Color.accentColor : .secondary)
                        Text(item.rawValue).fontWeight(page == item ? .medium : .regular).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 33)
                    .background(page == item ? Color.accentColor.opacity(0.14) : .clear, in: .rect(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(page == item ? .isSelected : [])
            }
            Spacer()
            Button { model.showSetup() } label: {
                Label(model.permissions.allGranted ? "Permissions" : "Finish setup",
                      systemImage: model.permissions.allGranted ? "checkmark.shield" : "exclamationmark.triangle")
            }
            .buttonStyle(.plain)
            .foregroundStyle(model.permissions.allGranted ? Color.secondary : Color.orange)
            .padding(.leading, 10)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 20)
        .frame(width: 196)
        .frame(maxHeight: .infinity)
        .background(.thinMaterial)
    }

    @ViewBuilder private var panel: some View {
        VStack(alignment: .leading, spacing: 17) {
            switch page {
            case .typing: typing
            case .models: models
            case .writing: WritingSettings(typesLive: typesLive, canPaste: insertionMethod != TextInserter.Method.type.rawValue)
            case .waveform: WaveformSettings(model: model)
            case .history: history
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var typing: some View {
        if !model.permissions.allGranted {
            HStack {
                Label("Allow Microphone and Accessibility to dictate.", systemImage: "lock")
                Spacer()
                Button("Set Up…") { model.showSetup() }
            }
        }
        SettingsGroup {
            LabeledContent {
                ShortcutRecorder(hotkey: model.hotkey).disabled(!model.hotkey.isEnabled)
            } label: {
                SettingTitle("Hold to talk", detail: "Release to insert. Esc cancels and Delete starts over.")
            }
            Divider()
            Toggle(isOn: $handsFree) {
                SettingTitle("Hands-free shortcuts", detail: "Double-tap \(model.hotkey.displayName) or add Space while holding. Press \(model.hotkey.displayName) again to finish.")
            }
        }
        SettingsGroup {
            LabeledContent("Microphone") {
                Picker("Microphone", selection: $microphone) {
                    Text("Automatic").tag(Microphone.automatic)
                    Text("Built-in microphone").tag(Microphone.builtIn)
                    Text("System default").tag(Microphone.systemDefault)
                    let others = Microphone.available.filter { $0.uniqueID != "BuiltInMicrophoneDevice" }
                    if !others.isEmpty {
                        Divider()
                        ForEach(others, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    }
                }
                .labelsHidden().frame(maxWidth: 214, alignment: .trailing)
            }
            if let mic = Microphone.resolve(microphone) {
                Text("Using \(mic.localizedName)").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Toggle("Play start and stop sounds", isOn: $playSounds)
        }
        SettingsGroup {
            Toggle(isOn: $typesLive) {
                SettingTitle("Type words as you speak", detail: typesLive ? "Corrections happen in the text field when you finish." : "Only the finished text goes into your app.")
            }
            Divider()
            LabeledContent("Insert finished text by") {
                Picker("Insert finished text by", selection: $insertionMethod) {
                    ForEach(TextInserter.Method.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .labelsHidden()
            }
            if !model.embedded {
                Divider()
                Toggle("Open Murmur at login", isOn: Binding(get: { model.launchAtLogin.isEnabled },
                                                           set: { model.launchAtLogin.set($0) }))
                if model.launchAtLogin.needsApproval {
                    Button("Allow in Login Items…") { model.launchAtLogin.openSystemSettings() }
                }
                if let error = model.launchAtLogin.lastError { Text(error).font(.callout).foregroundStyle(.red) }
            }
        }
    }

    @ViewBuilder private var models: some View {
        Label("Audio stays on this Mac.", systemImage: "lock")
            .font(.callout).foregroundStyle(.secondary)
        SettingsGroup {
            ForEach(TranscriptionEngine.Kind.allCases) { item in
                if item != TranscriptionEngine.Kind.allCases.first { Divider() }
                let available = item.localModel?.available ?? true
                Button { engine = item.rawValue } label: {
                    HStack(spacing: 12) {
                        Image(systemName: engine == item.rawValue ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(engine == item.rawValue ? Color.accentColor : Color.secondary)
                        SettingTitle(item.title, detail: available ? item.detail : "Requires the offline helper and \(item.title) model files.")
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!available || model.dictation.state != .idle)
                .accessibilityAddTraits(engine == item.rawValue ? .isSelected : [])
            }
            if engine == TranscriptionEngine.Kind.mixed.rawValue {
                Toggle("Type Hindi as English", isOn: $translateHindi)
                    .help("If a translation pack is missing, Murmur keeps the original words.")
            }
        }
        .onChange(of: engine) {
            let kind = TranscriptionEngine.Kind(rawValue: engine) ?? .speech
            model.dictation.refreshWordModel()
            guard !model.dictation.isSuspended else { return }
            LocalSpeech.shared.prepare(kind.localModel)
            Task {
                if kind == .dictation { await model.dictation.recognizer.prepare(vocabulary: .load()) }
                else { model.dictation.recognizer.release() }
                await model.dictation.prepareSpare()
            }
        }
        Text("Cohere and Parakeet use Apple Speech for live words. If the model is still loading or runs late, you keep the Apple result.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var history: some View {
        let recent = model.dictation.history.recent
        SettingsGroup {
            Toggle(isOn: $keepHistory) {
                SettingTitle("Save dictation history", detail: "Stores text and timing on this Mac. No audio is saved.")
            }
            .onChange(of: keepHistory) { model.dictation.invalidateWordModel() }
            Divider()
            LabeledContent("Keep history for") {
                Picker("Keep history for", selection: $historyDays) {
                    ForEach(DictationHistory.retentionChoices, id: \.self) {
                        Text(DictationHistory.title(forRetention: $0)).tag($0)
                    }
                }
                .labelsHidden()
            }
            .disabled(!keepHistory)
            .onChange(of: historyDays) { model.dictation.history.load(); model.dictation.invalidateWordModel() }
        }
        HStack {
            Text("Recent dictations").font(.headline)
            Spacer()
            Button("Show All…") { model.showHistory() }
        }
        SettingsGroup {
            if recent.isEmpty {
                Text("No saved dictations").foregroundStyle(.secondary)
            }
            ForEach(Array(recent.prefix(5).enumerated()), id: \.offset) { index, entry in
                if index != 0 { Divider() }
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.app ?? "Dictation").font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: entry.text.isEmpty ? "No transcript" : entry.text).lineLimit(1)
                    }
                    Spacer()
                    Text(entry.date, style: .time).font(.caption).foregroundStyle(.secondary)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(entry.text, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }
                    .accessibilityLabel("Copy dictation")
                    .buttonStyle(.borderless).disabled(entry.text.isEmpty)
                }
            }
        }
        HStack {
            Button("Show in Finder") { model.dictation.history.showInFinder() }
            Spacer()
            Button("Clear History…", role: .destructive) { confirmingClear = true }
                .disabled(recent.isEmpty)
        }
        .confirmationDialog("Delete your whole dictation history?", isPresented: $confirmingClear) {
            Button("Clear History", role: .destructive) { model.dictation.clearHistory() }
        }
    }
}

private struct SettingsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(isOn: configuration.$isOn) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
    }
}

private struct SettingsRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.label
            Spacer(minLength: 0)
            configuration.content
        }
    }
}

struct SettingsGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 11) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(15)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.76), in: .rect(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.09)))
    }
}

struct SettingTitle: View {
    let title: String
    let detail: String
    init(_ title: String, detail: String) { self.title = title; self.detail = detail }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).fontWeight(.medium)
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
    }
}

private extension TranscriptionEngine.Kind {
    var detail: String {
        switch self {
        case .speech: "Fast on-device transcription with vocabulary corrections."
        case .cohere: "A second pass for English, with punctuation and speech cleanup."
        case .parakeet: "A quick second pass for English using a local Core ML model."
        case .dictation: "Uses your vocabulary to guide recognition as you speak."
        case .voted: "Compares three readings and uses saved words to break ties."
        case .mixed: "Keeps English and Hindi together, with optional translation."
        }
    }
}

/// Click, then press a key combination. Needs at least one of ⌃⌥⌘ (or an F-key) so a
/// plain letter can't be hijacked system-wide. Esc stops recording.
private struct ShortcutRecorder: View {
    let hotkey: HotkeyManager
    @State private var isRecording = false
    @State private var monitor: Any?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack {
                Button(isRecording ? "Press keys…" : hotkey.displayName) {
                    isRecording ? stop() : start()
                }
                .frame(minWidth: 110)
                if hotkey.shortcut != .default {
                    Button("Reset") { apply(.default) }
                }
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(.red)
            }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        message = nil
        isRecording = true
        hotkey.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = Int(event.keyCode)
            if code == kVK_Escape {
                stop()
                return nil
            }
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            let isFunctionKey = Shortcut.isFunctionKey(code)
            guard !flags.intersection([.control, .option, .command]).isEmpty || isFunctionKey else {
                message = "Include ⌃, ⌥ or ⌘ (or use an F-key)."
                return nil
            }
            apply(Shortcut(keyCode: UInt32(code), flags: flags))
            stop()
            return nil
        }
    }

    private func apply(_ shortcut: Shortcut) {
        message = hotkey.change(to: shortcut) ? nil : "\(shortcut.displayName) is taken by another app."
    }

    private func stop() {
        guard isRecording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
        hotkey.resume() // no-op if apply() already registered the new shortcut
    }
}
