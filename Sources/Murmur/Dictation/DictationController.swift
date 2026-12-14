import MurmurCore
import AppKit
import AVFoundation
import os
import SwiftUI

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
    /// Set by `--test-dictation`: type the words as they are spoken whatever the setting
    /// (`--test-no-live`: never).
    var typesLive: Bool?
    /// Turns the ⌫ and Esc hotkeys off (true) and back on while Murmur deletes words it typed.
    @ObservationIgnored var suspendCancelKeys: (Bool) -> Void = { _ in }

    /// Mic loudness, shared with the pill.
    let meter = LevelMeter()
    /// Analyzer with the vocabulary compiled in, reused across dictations.
    @ObservationIgnored let recognizer = PersistentRecognizer()
    @ObservationIgnored let pill: FlowPill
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
    /// Types this recording's words into the field as they are spoken; nil with the setting off.
    @ObservationIgnored private var typer: LiveTyper?
    /// The newest answer about each field this dictation read on whether it is a password
    /// field (key-up included): at release it lets a field that is slow to answer still get its
    /// text, and keeps a known password field refused.
    @ObservationIgnored private var evidence = TextInserter.Evidence()
    /// Re-reads `evidence` until the recording ends.
    @ObservationIgnored private var focusTask: Task<Void, Never>?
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
        pill.listening() // bars wait for the new mic start
        focusTask?.cancel()
        let oldStart = startTask
        let oldTyper = typer
        typer = nil
        Task {
            // The words typed so far go before the new recording types any.
            await oldTyper?.erase()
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
        evidence = TextInserter.Evidence()
        let typer = insertsText && (typesLive ?? LiveTyper.isEnabled)
            ? LiveTyper(evidence: evidence, suspendCancelKeys: suspendCancelKeys) : nil
        self.typer = typer
        if typer != nil || logsTranscripts {
            session.onLiveText = { [weak self, weak session] settled, pending in
                // Only while the key is held: the release writes the final text itself.
                guard let self, let session, self.session === session, self.state != .finalizing else { return }
                typer?.show(settled: settled, pending: pending)
                if self.logsTranscripts { Self.log.notice("live: \(settled, privacy: .public) [\(pending, privacy: .public)]") }
            }
        }
        // Also with live typing off, for the password-field check at release.
        trackFocus(of: session, asksForTree: typer != nil)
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
                // Cancelled or replaced meanwhile: the failure is no longer the user's concern.
                guard self.session === session else { return false }
                self.reset()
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
        pill.transcribing()
        let startTask = self.startTask
        let pressedAt = self.pressedAt
        let typer = self.typer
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
                guard self.session === session else { return }
                if let error = error as? DictationError { self.fail(error) } else { self.fail(message: error.localizedDescription) }
                self.reset()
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
                switch await typer?.finish(with: text) ?? .nothingTyped {
                case .written:
                    Self.log.notice("live words turned into the final text, key-up→done \(ms(.now - releasedAt), privacy: .public)")
                    if !text.isEmpty { record(text, .inserted, nil) }
                    await self.logLanded(text)
                case .leftAsIs(let reason):
                    if !text.isEmpty {
                        record(text, .notInserted, "The field changed while you spoke (\(reason)), so Murmur left the words as they were.")
                    }
                    await self.logLanded(text)
                case .nothingTyped where !text.isEmpty && self.insertsText:
                    try await self.insert(text, releasedAt: releasedAt)
                    record(text, .inserted, nil)
                    await self.logLanded(text)
                case .nothingTyped:
                    if !text.isEmpty { record(text, .notInserted, nil) }
                }
                if self.session === session {
                    self.pill.finished()
                    self.reset()
                    // Pop once the clipboard holds what the user had copied again, unless the
                    // next dictation has started by then.
                    await TextInserter.clipboardRestored()
                    if self.pressedAt == pressedAt { Sound.stop.play() }
                }
            } catch {
                record(text, .notInserted, error.localizedDescription)
                if self.session === session {
                    if let error = error as? DictationError { self.fail(error) } else { self.fail(message: error.localizedDescription) }
                    self.reset()
                }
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
        let typer = self.typer
        Task { await typer?.erase() }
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

    // MARK: Focus

    /// Reads every 0.5 s until the text is in which field has focus and whether it is a
    /// password field, for the check before writing. `asksForTree`: Electron apps and Firefox
    /// are asked to expose their text fields.
    private func trackFocus(of session: DictationSession, asksForTree: Bool) {
        focusTask?.cancel()
        focusTask = Task {
            while !Task.isCancelled {
                let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
                let read = await Task.detached { pid.flatMap { FocusedField.read(pid: $0, asksForTree: asksForTree) } }.value
                guard !Task.isCancelled, self.session === session else { return }
                var owner: pid_t = 0
                if let read, AXUIElementGetPid(read.element, &owner) == .success {
                    self.evidence.record(read.subrole, about: TextInserter.Field(pid: owner, element: read.element))
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    // MARK: Helpers

    private func insert(_ text: String, releasedAt: ContinuousClock.Instant) async throws {
        do {
            try await TextInserter.insert(text, holding: hotkeyModifiers, releasedAt: releasedAt, evidence: evidence)
        } catch TextInserter.Failure.notTrusted {
            throw DictationError.accessibilityNotAllowed
        }
    }

    /// Self-test: whether the focused field ends with the text, once.
    private func logLanded(_ text: String) async {
        guard logsTranscripts else { return }
        try? await Task.sleep(for: .milliseconds(500))
        let landed = TextInserter.focusedTextForTesting()
        let typed = LiveEdit.typeable(text)
        let matched = landed.map { $0.hasSuffix(typed) && $0.components(separatedBy: typed).count == 2 } ?? false
        Self.log.notice("focused text after insert (matched: \(matched ? "yes" : "no", privacy: .public)): \(landed ?? "(unreadable)", privacy: .public)")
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
        focusTask?.cancel()
    }

    private func fail(_ error: DictationError) {
        fail(message: error.localizedDescription)
        onError?(error)
    }

    private func fail(message: String) {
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
