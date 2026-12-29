import MurmurCore
import SwiftUI

struct PracticeView: View {
    let model: AppModel
    @State private var phrase = 0
    @State private var result: DictationController.Sample?
    @State private var tried = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let prompts = [
        "Please send me the updated notes before our meeting on Friday.",
        "Can you move the waveform back to the middle of the screen?",
        "Open Granola and Murmur both run on my Mac.",
        "I can meet you after lunch if the train arrives on time.",
    ]

    var body: some View {
        let dictation = model.dictation
        let finishing = dictation.state == .finalizing
        let reference = Self.prompts[phrase]
        SettingsGroup {
            HStack {
                Text("Read this aloud").font(.headline)
                Spacer()
                Button("Next phrase", systemImage: "arrow.right") {
                    result = nil
                    tried = false
                    phrase = (phrase + 1) % Self.prompts.count
                }
                .buttonStyle(.borderless)
                .disabled(dictation.isPracticing)
            }
            Text(verbatim: reference)
                .font(.system(size: 20, weight: .medium, design: .rounded))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 8)
            HStack(spacing: 10) {
                if dictation.isPracticing {
                    TimelineView(.animation(minimumInterval: reduceMotion ? 0.15 : 1 / 30)) { tick in
                        WaveformBars(phase: finishing ? .transcribing : .listening(live: dictation.state == .listening),
                                     level: dictation.meter.level,
                                     time: reduceMotion ? 0 : tick.date.timeIntervalSinceReferenceDate)
                    }
                    .frame(width: 96, height: 32)
                    .background(Color(white: 0.1), in: Capsule())
                    Text(finishing ? "Finishing…" : "Listening").foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { model.hotkey.send(.cancel) }.disabled(finishing)
                    Button("Finish") { model.hotkey.send(.finish) }.buttonStyle(.borderedProminent).disabled(finishing)
                } else {
                    Label(TranscriptionEngine.Kind.current.title, systemImage: "cpu")
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.permissions.microphoneGranted {
                        Button(result == nil ? "Start test" : "Try again", systemImage: "mic.fill") {
                            result = nil
                            tried = true
                            dictation.practice(start: { model.hotkey.send(.toggle) }, receive: { result = $0 })
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.hotkey.isEnabled || dictation.state != .idle)
                    } else {
                        Button("Set Up Microphone…") { model.showSetup() }
                    }
                }
            }
        }
        if let result {
            SettingsGroup {
                HStack {
                    Text("What Murmur heard").font(.headline)
                    Spacer()
                    Text("\(result.engine.title) · \(result.latencyMs) ms").font(.callout).foregroundStyle(.secondary)
                }
                if result.usedFallback {
                    Text("Apple Speech finished this test because the second pass was unavailable or late.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if result.text.isEmpty {
                    Text("No speech detected. Check your microphone and try again.")
                } else {
                    Text(verbatim: result.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Divider()
                    if let comparison = WordComparison(expected: reference, actual: result.text) {
                        ComparisonSummary(score: comparison)
                    }
                }
            }
        } else if !dictation.isPracticing {
            if tried, let error = dictation.lastError {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            } else {
                Text("Start the test, read the phrase, then choose Finish. The test stops after 45 seconds. You’ll see your transcript, word edits, and recognition time.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        Label("Tests stay out of history and never type or paste into another app.", systemImage: "lock")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .task(id: dictation.isPracticing) {
                guard dictation.isPracticing else { return }
                try? await Task.sleep(for: .seconds(45))
                if !Task.isCancelled && dictation.isPracticing { model.hotkey.send(.finish) }
            }
            .onDisappear { stop() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stop() }
    }

    private func stop() {
        if model.dictation.isPracticing { model.hotkey.send(.cancel) }
    }
}

struct ComparisonSummary: View {
    let score: WordComparison

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("\(score.edits) word \(score.edits == 1 ? "edit" : "edits") in \(score.referenceWords) reference \(score.referenceWords == 1 ? "word" : "words")")
                Spacer()
                if score.accuracy >= 0 {
                    Text(score.accuracy, format: .percent.precision(.fractionLength(1)))
                        .font(.headline.monospacedDigit())
                }
            }
            Text("This sample only. Case and punctuation are ignored.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct CompareDictationView: View {
    let actual: String
    @Environment(\.dismiss) private var dismiss
    @State private var reference = ""
    @State private var score: WordComparison?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Check a dictation").font(.title2.weight(.semibold))
            Text("Saved transcript").font(.headline)
            ScrollView {
                Text(verbatim: actual).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 128)
            Text("What you meant to say").font(.headline)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $reference)
                    .scrollContentBackground(.hidden)
                    .font(.body)
                    .accessibilityLabel("What you meant to say")
                if reference.isEmpty {
                    Text("Enter the intended words for this dictation.")
                        .foregroundStyle(.tertiary).padding(.horizontal, 5).allowsHitTesting(false)
                }
            }
            .frame(height: 112)
            .padding(8)
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.32)))
            if let score { ComparisonSummary(score: score) }
            HStack {
                Text("This comparison isn’t saved.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 462)
        .padding(24)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: reference) {
            score = nil
            guard !reference.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let work = Task.detached { [reference, actual] in WordComparison(expected: reference, actual: actual) }
            let value = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            if !Task.isCancelled { score = value }
        }
    }
}
