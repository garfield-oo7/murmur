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
            Text("Compact drops a closing period. Structured adds space after greetings and formats spoken lists.")
            if typesLive || !canPaste {
                Text("For line breaks, turn off live typing and choose Paste or Accessibility API in Voice typing.")
            }
            Text("Styles use the app name. Code editors and terminals keep their formatting.")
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
        LabeledContent(title) {
            Picker(title, selection: $style) {
                Text("Natural").tag(DictationWriting.Style.natural)
                Text("Compact").tag(DictationWriting.Style.compact)
                Text("Structured").tag(DictationWriting.Style.structured)
            }
            .labelsHidden()
            .frame(width: 144, alignment: .trailing)
        }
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
    }
}
