import MurmurCore
import AppKit
import AVFoundation
import Carbon.HIToolbox
import os

/// Hold-to-talk state machine: idle → starting → listening → finalizing → idle.
/// Esc while holding, or a very short tap, cancels.
@Observable
final class DictationController {
    enum State: Equatable {
        case idle
        case starting
        case listening
        case finalizing
    }

    private(set) var state = State.idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    @ObservationIgnored var onStateChange: ((State) -> Void)?
    private(set) var lastTranscript: String?
    private(set) var lastError: String?

    /// Holds shorter than this are treated as accidental taps.
    static let minimumHold: Duration = .milliseconds(300)
    /// Set by `--test-dictation`: logs the transcript publicly for automated checks.
    var logsTranscripts = false
    /// Set by `--test-audio`: transcribe this file instead of the microphone.
    var testAudio: URL?
    /// Set by `--test-no-insert`: keep the text in the menu only.
    var insertsText = true

    /// Mic loudness, shared with the pill.
    let meter = LevelMeter()
    /// Analyzer with the vocabulary compiled in, reused across dictations.
    @ObservationIgnored let recognizer = PersistentRecognizer()
    @ObservationIgnored let pill: FlowPill
    @ObservationIgnored let cursorCaption = CursorCaption()
    let history = DictationHistory()

    init() {
        pill = FlowPill(meter: meter)
    }

    @ObservationIgnored private var session: DictationSession?
    @ObservationIgnored private var startTask: Task<Bool, Never>?
    @ObservationIgnored private var pressedAt = ContinuousClock.now
    /// Between ⌫ and the new recording starting.
    @ObservationIgnored private var isRestarting = false
    /// Whether the hotkey is still held, for a release or Esc during a restart.
    @ObservationIgnored private var keyIsDown = false
    /// The app being dictated into, for the history.
    @ObservationIgnored private var targetApp: NSRunningApplication?
    /// The shortcut's modifiers, which may still be down when the text is inserted.
    @ObservationIgnored private var hotkeyModifiers: CGEventFlags = []
    /// The live-text setting, read when a recording starts.
    @ObservationIgnored private var placement = LiveTextPlacement.off
    /// Where the focused text field is: nil until the first read for this recording.
    @ObservationIgnored private var anchor: TextAnchor?
    /// Re-reads `anchor` while the key is held.
    @ObservationIgnored private var anchorTask: Task<Void, Never>?
    /// The latest live text from the session.
    @ObservationIgnored private var liveCaption = (settled: "", pending: "")
    @ObservationIgnored var onError: ((DictationError) -> Void)?
    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "dictation")

    // MARK: Hotkey events

    func keyDown(holding modifiers: CGEventFlags = []) {
        guard state == .idle else { return } // ignore presses while finalizing
        guard testAudio != nil || AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            fail(.microphoneNotAllowed)
            return
        }
        keyIsDown = true
        hotkeyModifiers = modifiers
        targetApp = NSWorkspace.shared.frontmostApplication
        startSession()
    }

    /// ⌫ while holding: throw away what's been said and start a new recording.
    func restart() {
        guard state == .starting || state == .listening, let old = session, !isRestarting else { return }
        Self.log.notice("restarted")
        isRestarting = true
        session = nil
        pill.listening() // clears the caption; bars wait for the new mic start
        stopLiveText()
        let oldStart = startTask
        Task {
            _ = await oldStart?.value
            await old.cancel()
            self.isRestarting = false
            guard self.keyIsDown else {
                // Released or cancelled while restarting: nothing was said since ⌫.
                self.reset()
                self.pill.finished()
                return
            }
            self.startSession()
        }
    }

    private func startSession() {
        pressedAt = .now
        state = .starting
        lastError = nil
        meter.reset()
        pill.listening()

        let session = DictationSession(pressedAt: pressedAt, recognizer: recognizer, meter: meter, testAudio: testAudio)
        self.session = session
        placement = .current
        anchor = nil
        liveCaption = ("", "")
        if placement != .off || logsTranscripts {
            session.onLiveText = { [weak self, weak session] settled, pending in
                guard let self, let session, self.session === session else { return }
                // The final text comes after release, when the anchor is no longer re-read.
                if self.state == .finalizing, IsSecureEventInputEnabled() { self.anchor = .secure }
                self.liveCaption = (settled, pending)
                self.showLiveText()
                if self.logsTranscripts { Self.log.notice("live: \(settled, privacy: .public) [\(pending, privacy: .public)]") }
            }
        }
        if placement != .off { trackAnchor(of: session) }
        // The mic needs ~0.25 s to deliver audio; the sound and the bars coming alive
        // mean "go ahead and speak".
        session.onMicLive = { [weak self, weak session] in
            guard let self, let session, self.session === session, self.state != .idle else { return }
            Sound.start.play()
            self.pill.micLive()
        }
        startTask = Task {
            do {
                try await session.start()
            } catch {
                Self.log.error("start failed: \(error, privacy: .public)")
                if self.session === session { self.reset() }
                if let error = error as? DictationError { self.fail(error) } else { self.fail(message: error.localizedDescription) }
                return false
            }
            // Released or cancelled while the mic was starting: those paths take over.
            if self.session === session, self.state == .starting { self.state = .listening }
            return true
        }
    }

    func keyUp() {
        keyIsDown = false
        guard !isRestarting else { return }
        guard state == .starting || state == .listening, let session else { return }
        let releasedAt = ContinuousClock.now
        let held = releasedAt - pressedAt
        guard held >= Self.minimumHold else {
            Self.log.notice("tap of \(ms(held), privacy: .public) ignored")
            cancel(quietly: true)
            return
        }
        state = .finalizing
        anchorTask?.cancel()
        pill.transcribing()
        let startTask = self.startTask
        Task {
            guard await startTask?.value == true, self.session === session else { return }
            let app = self.targetApp
            let record = { (text: String, outcome: HistoryEntry.Outcome, error: String?) in
                self.record(session, app: app, held: held, text: text, outcome: outcome, error: error)
            }
            let text: String
            do {
                text = try await session.finish()
            } catch {
                Self.log.error("finish failed: \(error, privacy: .public)")
                record("", .failed, error.localizedDescription)
                if let error = error as? DictationError { self.fail(error) } else { self.fail(message: error.localizedDescription) }
                if self.session === session { self.reset() }
                return
            }
            self.logTimings(session.timings, held: held)
            if text.isEmpty {
                Self.log.notice("no speech recognized")
            } else {
                self.lastTranscript = text
                if self.logsTranscripts { Self.log.notice("transcript: \(text, privacy: .public)") }
            }
            do {
                if !text.isEmpty, self.insertsText {
                    try await self.insert(text, releasedAt: releasedAt)
                    record(text, .inserted, nil)
                    if self.logsTranscripts {
                        try? await Task.sleep(for: .milliseconds(500))
                        let landed = TextInserter.focusedTextForTesting() ?? "(unreadable)"
                        Self.log.notice("focused text after insert: \(landed, privacy: .public)")
                    }
                } else if !text.isEmpty {
                    record(text, .notInserted, nil)
                }
                self.pill.finished()
                self.cursorCaption.finished()
                if self.session === session { self.reset() }
                // Pop once the clipboard holds what the user had copied again, unless the
                // next dictation has started by then.
                await TextInserter.pendingRestore?.value
                if self.state == .idle { Sound.stop.play() }
            } catch {
                record(text, .notInserted, error.localizedDescription)
                if let error = error as? DictationError { self.fail(error) } else { self.fail(message: error.localizedDescription) }
                if self.session === session { self.reset() }
            }
            // Pick up vocabulary edits for next time (no-op if unchanged).
            if TranscriptionEngine.Kind.current == .dictation {
                await self.recognizer.prepare(vocabulary: .load())
            }
        }
    }

    /// Esc while holding (or a too-short tap): throw the recording away.
    func cancel(quietly: Bool = false) {
        keyIsDown = false
        if isRestarting {
            Sound.cancel.play()
            pill.cancelled()
            return
        }
        guard let session, state != .idle else { return }
        reset()
        stopLiveText()
        if quietly {
            pill.finished()
        } else {
            Self.log.notice("cancelled")
            Sound.cancel.play()
            pill.cancelled()
        }
        let startTask = self.startTask
        Task {
            _ = await startTask?.value
            await session.cancel()
        }
    }

    // MARK: Live text

    /// Reads where the focused text field is at key-down and every 0.5 s until release, so
    /// the live text follows focus and hides at once in a password field.
    private func trackAnchor(of session: DictationSession) {
        anchorTask?.cancel()
        let enablingAccessibility = placement == .cursor
        anchorTask = Task {
            while !Task.isCancelled {
                let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
                let height = NSScreen.screens.first?.frame.height ?? 0
                let anchor = await Task.detached {
                    pid.map { TextAnchor.resolve(pid: $0, primaryScreenHeight: height, enablingAccessibility: enablingAccessibility) }
                        ?? TextAnchor.none
                }.value
                guard !Task.isCancelled, self.session === session else { return }
                self.anchor = anchor
                self.showLiveText()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// Shows the latest live text where the setting and the focused field allow: in the
    /// panel at the text cursor, in the pill's caption, or nowhere (setting off, a password
    /// field, or the field not read yet).
    private func showLiveText() {
        let (settled, pending) = liveCaption
        var inPill = false
        switch (placement, anchor) {
        case (.off, _), (_, nil), (_, .secure?):
            cursorCaption.hide()
        case (.pill, _), (.cursor, .some(.none)):
            cursorCaption.hide()
            inPill = true
        case (.cursor, let field?):
            cursorCaption.show(settled: settled, pending: pending, at: field)
        }
        pill.liveText(settled: inPill ? settled : "", pending: inPill ? pending : "")
    }

    private func stopLiveText() {
        anchorTask?.cancel()
        cursorCaption.hide()
    }

    // MARK: Helpers

    private func insert(_ text: String, releasedAt: ContinuousClock.Instant) async throws {
        do {
            try await TextInserter.insert(text, holding: hotkeyModifiers, releasedAt: releasedAt)
        } catch TextInserter.Failure.notTrusted {
            throw DictationError.accessibilityNotAllowed
        }
    }

    private func record(_ session: DictationSession, app: NSRunningApplication?, held: Duration,
                        text: String, outcome: HistoryEntry.Outcome, error: String?) {
        history.record(HistoryEntry(
            app: app?.localizedName, bundleID: app?.bundleIdentifier,
            heard: session.heard, text: text, outcome: outcome, error: error,
            heldSeconds: held / .seconds(1),
            latencyMs: Int(session.timings.releaseToText / .milliseconds(1))))
    }

    private func reset() {
        session = nil
        state = .idle
    }

    private func fail(_ error: DictationError) {
        fail(message: error.localizedDescription)
        onError?(error)
    }

    private func fail(message: String) {
        stopLiveText()
        lastError = message
        Sound.cancel.play()
        pill.failed()
    }

    private func logTimings(_ t: DictationSession.Timings, held: Duration) {
        Self.log.notice("""
            dictation: held \(ms(held), privacy: .public), source \(t.source, privacy: .public), \
            capture start \(ms(t.captureStart), privacy: .public), prepare \(ms(t.prepare), privacy: .public), \
            press→first audio \(t.pressToFirstAudio.map(ms) ?? "–", privacy: .public), \
            press→first text \(t.pressToFirstLiveText.map(ms) ?? "–", privacy: .public), \
            audio \(t.audioSeconds, format: .fixed(precision: 2), privacy: .public)s in \(t.buffers, privacy: .public) buffers, \
            drain ended early \(t.drainEndedEarly, privacy: .public), \
            mic peak \(self.meter.peakDB, format: .fixed(precision: 1), privacy: .public) dBFS, \
            shared analyzer \(t.sharedAnalyzer, privacy: .public), \
            first timestamp \(t.firstTimestamp ?? -1, format: .fixed(precision: 3), privacy: .public)s, \
            unsettled en \(seconds(t.englishTail), privacy: .public) hi \(seconds(t.hinglishTail), privacy: .public), \
            finalize en \(t.englishFinalize.map(ms) ?? "–", privacy: .public) hi \(t.hinglishFinalize.map(ms) ?? "–", privacy: .public), \
            release→text \(ms(t.releaseToText), privacy: .public)
            """)
    }
}

private func seconds(_ value: Double?) -> String {
    value.map { String(format: "%.2fs", $0) } ?? "–"
}

/// Short system sounds for start / stop / cancel. Fire-and-forget.
enum Sound: String {
    case start = "Tink"
    case stop = "Pop"
    case cancel = "Funk"

    func play() {
        guard UserDefaults.standard.object(forKey: "playSounds") as? Bool ?? true else { return }
        NSSound(named: rawValue)?.play()
    }
}
