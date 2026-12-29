import MurmurCore
import SwiftUI

struct WritingSettings: View {
    let typesLive: Bool
    let canPaste: Bool
    @AppStorage(WritingPreferences.fillersKey) private var removeFillers = true
    @State private var showTerm = false
    @State private var saved: PersonalVocabulary.Addition?
    @State private var error: String?

    var body: some View {
        SettingsGroup {
            HStack {
                SettingTitle("Personal vocabulary", detail: "Teach Murmur a name or fix a recurring mishearing.")
                Spacer()
                Button("Add Term…") { showTerm = true }.buttonStyle(.borderedProminent)
            }
            HStack {
                Button("Open Vocabulary File") {
                    do { NSWorkspace.shared.open(try Vocabulary.ensureUserFile()) }
                    catch { self.error = error.localizedDescription }
                }
                if let saved {
                    Spacer()
                    Text("Added \(saved.term)").lineLimit(1)
                    Button("Undo") {
                        do { try saved.undo(); self.saved = nil }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .sheet(isPresented: $showTerm) {
            AddTermView { saved = $0; error = nil }
        }
        SettingsGroup {
            Toggle(isOn: $removeFillers) {
                SettingTitle("Clean up hesitations", detail: "Remove common fillers like “um” and short repeats like “I, I”.")
            }
            Divider()
            ForEach(DictationWriting.Destination.allCases, id: \.self) { destination in
                StyleRow(destination: destination)
            }
        }
        VStack(alignment: .leading, spacing: 5) {
            Text("Structured adds space after greetings and formats numbered lists.")
            if typesLive || !canPaste {
                Text("For line breaks, choose On release and Paste or Accessibility API in Voice typing.")
            }
            Text("Styles use the Mac app, including for browser tabs. Recognized code editors and terminals keep their formatting.")
        }
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct StyleRow: View {
    let destination: DictationWriting.Destination
    @AppStorage private var style: DictationWriting.Style

    init(destination: DictationWriting.Destination) {
        self.destination = destination
        _style = AppStorage(wrappedValue: .natural, WritingPreferences.key(for: destination))
    }

    var body: some View {
        LabeledContent {
            Picker(title, selection: $style) {
                Text("Natural").tag(DictationWriting.Style.natural)
                Text("Formal").tag(DictationWriting.Style.formal)
                Text("Casual").tag(DictationWriting.Style.compact)
                Text("Very casual").tag(DictationWriting.Style.veryCasual)
                Text("Excited").tag(DictationWriting.Style.excited)
                Text("Structured").tag(DictationWriting.Style.structured)
            }
            .labelsHidden()
            .frame(width: 134, alignment: .trailing)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(verbatim: example).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var example: String {
        if style == .natural { return "Keep the original punctuation" }
        let sample = style == .structured ? "First, draft. Second, review." : "Thanks for the update."
        return DictationWriting.format(sample, style: style, removeFillers: false, allowLineBreaks: true)
    }

    private var title: String {
        switch destination {
        case .mail: "Email"
        case .work: "Work chat"
        case .personal: "Personal messages"
        case .other: "Other apps"
        }
    }
}

struct AddTermView: View {
    let onSave: (PersonalVocabulary.Addition) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var spelling = ""
    @State private var heard = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a term").font(.title2.weight(.semibold))
            TextField("Correct spelling", text: $spelling, prompt: Text("Correct spelling"))
                .textFieldStyle(.roundedBorder)
            TextField("Often heard as", text: $heard, prompt: Text("Often heard as (optional)"))
                .textFieldStyle(.roundedBorder)
            Text(heard.isEmpty ? "The spelling will be available for your next dictation." :
                    "Murmur will replace “\(heard)” with “\(spelling)” whenever it hears that phrase.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add Term") {
                    do {
                        onSave(try PersonalVocabulary.save(term: spelling, heard: heard, in: Vocabulary.ensureUserFile()))
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
                .disabled(spelling.trimmingCharacters(in: .whitespaces).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 400)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
