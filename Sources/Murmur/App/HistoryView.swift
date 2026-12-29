import MurmurCore
import SwiftUI

struct HistoryView: View {
    let history: DictationHistory
    @State private var entries: [HistoryEntry] = []
    @State private var query = ""
    @State private var copied: Int?
    @State private var loaded = false
    @State private var comparison: HistoryEntry?

    private var matching: [Int] {
        entries.indices.filter { index in
            let entry = entries[index]
            return query.isEmpty || entry.text.localizedCaseInsensitiveContains(query)
                || entry.app?.localizedCaseInsensitiveContains(query) == true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search dictations or apps", text: $query)
                    .textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(16)
            Divider()
            let indices = matching
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if indices.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("No dictations yet", systemImage: "waveform",
                        description: Text(history.isEnabled ? "Your saved text will appear here." : "History is turned off in Settings."))
                } else {
                    ContentUnavailableView.search(text: query)
                }
            } else {
                List {
                    let groups = Dictionary(grouping: indices) { Calendar.current.startOfDay(for: entries[$0].date) }
                    ForEach(groups.keys.sorted(by: >), id: \.self) { day in
                        Section(day.formatted(.dateTime.weekday(.wide).month().day().year())) {
                            ForEach(groups[day] ?? [], id: \.self) { index in
                                row(entries[index], index: index)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
            Divider()
            HStack {
                Label("Saved on this Mac", systemImage: "lock")
                Spacer()
                Button("Show File") { history.showInFinder() }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(minWidth: 390, idealWidth: 560, minHeight: 340, idealHeight: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(item: $comparison) { entry in
            CompareDictationView(actual: entry.text)
        }
        .task(id: history.revision) {
            let snapshot = await history.entries()
            guard !Task.isCancelled else { return }
            copied = nil
            entries = snapshot.reversed()
            loaded = true
        }
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copied = nil }
        }
    }

    private func row(_ entry: HistoryEntry, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                if let app = entry.app { Text(app).fontWeight(.medium).lineLimit(1).truncationMode(.middle) }
                Text(entry.date, style: .time).fixedSize()
                if entry.outcome != .inserted {
                    Text(entry.outcome == .failed ? "Failed" : "Not inserted").foregroundStyle(.orange)
                }
                Spacer()
                if !entry.text.isEmpty {
                    Button("Check wording…") { comparison = entry }.buttonStyle(.borderless).fixedSize()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(entry.text, forType: .string)
                        copied = index
                    } label: {
                        Label(copied == index ? "Copied" : "Copy", systemImage: copied == index ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .fixedSize()
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if !entry.text.isEmpty {
                Text(verbatim: entry.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let error = entry.error {
                Text(verbatim: error).font(.callout).foregroundStyle(.secondary)
            }
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 5) {
                    if entry.heard != entry.text, !entry.heard.isEmpty {
                        Text(verbatim: entry.heard).textSelection(.enabled)
                    }
                    if let name = entry.engine.flatMap(TranscriptionEngine.Kind.init) { Text(name.title) }
                    Text("Text ready in \(entry.latencyMs) ms")
                    if let ms = entry.insertionMs { Text("Insertion finished in \(ms) ms") }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: { Text("Recognition details") }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 9)
    }
}
