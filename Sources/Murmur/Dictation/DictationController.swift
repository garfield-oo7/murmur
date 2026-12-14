import MurmurCore
import AppKit
import AVFoundation
import Carbon.HIToolbox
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

    /// Mic loudness, shared with the pill.
    let meter = LevelMeter()
    /// Analyzer with the vocabulary compiled in, reused across dictations.
    @ObservationIgnored let recognizer = PersistentRecognizer()
    @ObservationIgnored let pill: FlowPill
    @ObservationIgnored let cursorCaption = CursorCaption()
    let history = DictationHistory()

    init() {
        pill = FlowPill(meter: meter)
        cursorCaption.onBoxFrame = { [pill] in pill.avoid($0) }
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
    /// The last read that answered whether the focused element is a password field. Live
    /// text shows only from it. Nil after key-down, key-up or a focus change until a read
    /// answers.
    @ObservationIgnored private var confirmed: ConfirmedAnchor?
    /// The last completed answer on whether the focused element is a password field, kept
    /// for the whole dictation (key-up included): at release it lets a field that is slow to
    /// answer still get its text.
    @ObservationIgnored private var verdict: TextInserter.Verdict?
    /// Completed reads so far, the stamp of the next `verdict`.
    @ObservationIgnored private var verdictCount = 0
    /// Re-reads `confirmed` and `verdict` until the recording ends.
    @ObservationIgnored private var anchorTask: Task<Void, Never>?
    /// The latest live text from the session.
    @ObservationIgnored private var liveCaption = (settled: "", pending: "")
    /// Between key-up and the first read started after it: only a box already up stays.
    @ObservationIgnored private var recheckingAtKeyUp = false
    /// Set right before the text is written: no live words show after that.
    @ObservationIgnored private var liveTextEnded = false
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
        // Above the waveform with no waveform shows nothing.
        if placement == .pill, !pill.isEnabled { placement = .off }
        confirmed = nil
        verdict = nil
        liveCaption = ("", "")
        recheckingAtKeyUp = false
        liveTextEnded = false
        // The last recording's panel may still be fading out.
        cursorCaption.hide()
        if placement != .off || logsTranscripts {
            session.onLiveText = { [weak self, weak session] settled, pending in
                guard let self, let session, self.session === session else { return }
                self.liveCaption = (settled, pending)
                self.showLiveText()
                if self.logsTranscripts { Self.log.notice("live: \(settled, privacy: .public) [\(pending, privacy: .public)]") }
            }
        }
        // Also with live text off, for the password-field check at release.
        trackAnchor(of: session)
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
        // The final words show only once a read started now finds no password field. A box
        // keeps the words it drew meanwhile; it never shows the final text.
        if placement != .off {
            if cursorCaption.showsBox { recheckingAtKeyUp = true } else { confirmed = nil }
            showLiveText()
            trackAnchor(of: session)
        }
        let startTask = self.startTask
        let pressedAt = self.pressedAt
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
                if self.session === session {
                    self.pill.finished()
                    self.cursorCaption.finished()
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

    /// Reads where the focused text field is now and every 0.5 s until the text is in, so the
    /// live text follows focus and hides in a password field.
    private func trackAnchor(of session: DictationSession) {
        anchorTask?.cancel()
        let reads: TextAnchor.Reads = switch placement {
        case .box: .box
        case .cursor: .field
        case .pill, .off: .secureOnly
        }
        anchorTask = Task {
            while !Task.isCancelled {
                let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
                let height = NSScreen.screens.first?.frame.height ?? 0
                let read = await Task.detached {
                    pid.map { TextAnchor.resolve(pid: $0, primaryScreenHeight: height, reads: reads) }
                        ?? TextAnchor.Read(anchor: .noField, element: nil)
                }.value
                guard !Task.isCancelled, self.session === session else { return }
                // Only a completed subrole read changes the verdict; a timeout leaves it.
                var owner: pid_t = 0
                if let element = read.element, let secure = read.subroleSecure,
                   AXUIElementGetPid(element, &owner) == .success {
                    self.verdictCount += 1
                    self.verdict = TextInserter.Verdict(element: TextInserter.Field(pid: owner, element: element),
                                                        secure: secure, stamp: self.verdictCount)
                }
                let rechecked = self.recheckingAtKeyUp
                self.recheckingAtKeyUp = false
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                    // Read from an app that has lost focus since: read the new one now.
                    self.confirmed = nil
                    self.showLiveText()
                    continue
                }
                // The read started at key-up must answer for the box to stay.
                let sameField = self.confirmed?.covers(pid: pid, element: read.element) == true
                    && !(rechecked && read.anchor == .unknown)
                if read.boxTimedOut, sameField, let kept = self.confirmed, case .box = kept.anchor {
                    // Box reads that timed out on the same field keep its box until it is too old,
                    // then the panel goes where this read found the caret.
                    self.confirmed = ConfirmedAnchor(pid: pid, element: read.element, anchor: kept.anchor,
                                                     panelAnchor: read.anchor)
                } else if read.anchor != .unknown {
                    self.confirmed = ConfirmedAnchor(pid: pid, element: read.element, anchor: read.anchor,
                                                     panelAnchor: read.panelAnchor)
                } else if !sameField {
                    // No answer, and not about the field already checked: it may be a password field.
                    self.confirmed = nil
                }
                // After key-up the box's words belong to its field; another field gets none.
                if self.state == .finalizing, !sameField, self.cursorCaption.showsBox { self.cursorCaption.hide() }
                self.showLiveText()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// Shows the latest live text where the setting and the focused field allow: inside the
    /// text field, in the panel at the text cursor, in the pill's caption, or nowhere
    /// (setting off, a password field, or no read has confirmed the field isn't one).
    private func showLiveText() {
        guard !liveTextEnded else { return }
        let (settled, pending) = liveCaption
        // Checked on every update: a password field or another app may have taken focus since the last read.
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let anchor = IsSecureEventInputEnabled() ? .secure
            : confirmed.flatMap { $0.pid == front ? $0.current : nil } ?? .unknown
        var inPill = false
        switch (placement, anchor) {
        case _ where recheckingAtKeyUp:
            if case .box = anchor { cursorCaption.show(settled: settled, pending: pending, at: anchor, frozen: true) }
            else { cursorCaption.hide() }
        case (.off, _), (_, .unknown), (_, .secure):
            cursorCaption.hide()
        case (.pill, _), (_, .noField):
            cursorCaption.hide()
            inPill = true
        case (.box, _), (.cursor, _):
            // `.cursor` reads never find a box, so this is the panel there.
            cursorCaption.show(settled: settled, pending: pending, at: anchor, frozen: state == .finalizing)
        }
        pill.liveText(settled: inPill ? settled : "", pending: inPill ? pending : "")
    }

    private func stopLiveText() {
        anchorTask?.cancel()
        cursorCaption.hide()
        pill.liveText(settled: "", pending: "")
    }

    // MARK: Helpers

    private func insert(_ text: String, releasedAt: ContinuousClock.Instant) async throws {
        do {
            // Right before the first write: no live words over the text going in.
            try await TextInserter.insert(text, holding: hotkeyModifiers, releasedAt: releasedAt, verdict: { self.verdict }) {
                self.liveTextEnded = true
                // No fade: the pill's caption is gone before the text lands.
                withTransaction(\.disablesAnimations, true) { self.stopLiveText() }
            }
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
        anchorTask?.cancel()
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

/// A read that answered whether the focused element is a password field.
private struct ConfirmedAnchor {
    let pid: pid_t?
    let element: AXUIElement?
    let anchor: TextAnchor
    /// The caret or field a `.box` stands in for.
    let panelAnchor: TextAnchor

    /// `anchor`, or once a box's read is too old to trust its geometry, the panel's.
    var current: TextAnchor {
        if case .box(let box) = anchor, ContinuousClock.now - box.readAt > CursorCaption.boxLifetime { return panelAnchor }
        return anchor
    }

    /// Whether a read that got no answer may keep this anchor: the same app and the same
    /// element. A read that couldn't name the element may be about a password field.
    func covers(pid: pid_t?, element: AXUIElement?) -> Bool {
        guard pid == self.pid, let element else { return false }
        return self.element.map { CFEqual($0, element) } ?? false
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
