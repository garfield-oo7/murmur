import AppKit
import MurmurCore
import os

/// Keeps every dictation in `~/Library/Application Support/Murmur/History.jsonl`
/// (never leaves the Mac), and the latest few in memory for the menu.
@Observable
final class DictationHistory {
    static let enabledKey = "keepHistory"
    static let retentionKey = "historyRetentionDays"
    /// Retention choices in days; 0 keeps everything.
    static let retentionChoices = [7, 30, 90, 365, 0]
    static let menuCount = 10

    /// Newest first.
    private(set) var recent: [HistoryEntry] = []
    /// Off for automated test runs so they don't fill your history.
    @ObservationIgnored var isRecording = true

    @ObservationIgnored private let file: HistoryFile
    private(set) var revision = 0
    /// Writes the file in order, off the main thread.
    @ObservationIgnored private let writer = DispatchQueue(label: "murmur.history", qos: .utility)
    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "history")

    init(file: HistoryFile = HistoryFile()) {
        self.file = file
        load()
    }

    var isEnabled: Bool {
        MurmurPreferences.shared.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    static var retentionDays: Int {
        MurmurPreferences.shared.object(forKey: retentionKey) as? Int ?? 30
    }

    static func title(forRetention days: Int) -> String {
        switch days {
        case 0: "Forever"
        case 365: "1 year"
        default: "\(days) days"
        }
    }

    /// Drops expired entries and loads the latest ones for the menu.
    func load() {
        revision &+= 1
        do {
            let days = Self.retentionDays
            let file = self.file
            // After any queued write, so pruning can't drop it.
            recent = try writer.sync {
                guard days > 0 else { return file.loadRecent(limit: Self.menuCount) }
                let entries = try file.prune(olderThan: .now.addingTimeInterval(-Double(days) * 86_400))
                return Array(entries.suffix(Self.menuCount).reversed())
            }
        } catch {
            Self.log.error("load failed: \(error, privacy: .public)")
        }
    }

    func record(_ entry: HistoryEntry) {
        guard isRecording, isEnabled else { return }
        revision &+= 1
        recent.insert(entry, at: 0)
        if recent.count > Self.menuCount { recent.removeLast() }
        let (file, log) = (self.file, Self.log)
        writer.async {
            do {
                try file.append(entry)
            } catch {
                log.error("append failed: \(error, privacy: .public)")
            }
        }
    }

    func clear() {
        revision &+= 1
        recent = []
        let (file, log) = (self.file, Self.log)
        writer.async {
            do {
                try file.clear()
            } catch {
                log.error("clear failed: \(error, privacy: .public)")
            }
        }
    }

    func entries() async -> [HistoryEntry] {
        let file = self.file
        return await withCheckedContinuation { continuation in
            writer.async { continuation.resume(returning: file.load()) }
        }
    }

    func showInFinder() {
        if FileManager.default.fileExists(atPath: file.url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file.url])
        } else {
            let folder = file.url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        }
    }
}
