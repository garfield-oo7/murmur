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
    @ObservationIgnored var onIdle: (() -> Void)?
    private(set) var lastTranscript: String?

    struct Sample {
        let text: String
        let engine: TranscriptionEngine.Kind
        let latencyMs: Int
        let usedFallback: Bool
    }

    private var sampleReply: ((Sample) -> Void)?
    var isPracticing: Bool { sampleReply != nil }

    /// A practice result goes only to the requesting view. It never becomes a pending dictation.
    func practice(start: () -> Void, receive: @escaping (Sample) -> Void) {
        guard !isSuspended, state == .idle, !isPracticing else { return }
        sampleReply = receive
        start()
        if state == .idle { sampleReply = nil }
    }
    var recoverableText: String? {
        lastTranscript ?? history.recent.first(where: { !$0.text.isEmpty })?.text
    }

    func pasteLast(holding modifiers: CGEventFlags = []) {
        guard !isSuspended, state == .idle, let text = recoverableText else { return }
        interruptedDuringFinish = false
        state = .finalizing
        lastError = nil
        let destination = TextInserter.Destination(pid: NSWorkspace.shared.frontmostApplication?.processIdentifier)
        Task {
            defer { reset() }
            guard !interruptedDuringFinish else { return }
            do {
                try await insert(text, holding: modifiers, releasedAt: .now, destination: destination)
            } catch {
                if !interruptedDuringFinish { fail(message: error.localizedDescription, available: text) }
            }
        }
    }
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
    /// The next dictation's recognizers, made while idle.
    @ObservationIgnored let spares = SpareRecognizers()
    /// The next dictation's microphone, opened while idle but not started.
    @ObservationIgnored let spareMicrophone = SpareMicrophone()
    @ObservationIgnored let pill: FlowPill
    let history: DictationHistory

    private let embedded: Bool
    private(set) var isSuspended = false
    private var interruptedDuringFinish = false
    @ObservationIgnored private var pendingWrite: Task<Void, Error>?
    typealias Writer = @MainActor (String, CGEventFlags, ContinuousClock.Instant, TextInserter.Destination) async throws -> Void
    @ObservationIgnored var writeText: Writer = TextInserter.insert

    init(embedded: Bool = false, history: DictationHistory = DictationHistory()) {
        self.embedded = embedded
        self.history = history
        pill = FlowPill(meter: meter)
        spareMicrophone.onInvalidated = { [weak self] in Task { await self?.prepareSpare() } }
    }

    func setSuspended(_ suspended: Bool) {
        isSuspended = suspended
        guard suspended else { return }
        pendingPress = nil
        if state == .finalizing {
            interruptedDuringFinish = true
            typer?.abort()
            pendingWrite?.cancel()
        }
        if state == .starting || state == .listening { cancel(quietly: true) }
        if pill.phase != .hidden { pill.finished() }
        spareMicrophone.release()
        spares.release()
        if state == .idle { recognizer.release() }
    }

    private struct PendingPress {
        let modifiers: CGEventFlags
        let app: NSRunningApplication?
    }

    @ObservationIgnored private var session: DictationSession?
    @ObservationIgnored private var startTask: Task<Bool, Never>?
    @ObservationIgnored private var teardownTask: Task<Void, Never>?
    @ObservationIgnored private var teardownTyper: LiveTyper?
    @ObservationIgnored private var relaunchTask: Task<Void, Never>?
    @ObservationIgnored private var pendingPress: PendingPress?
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
    @ObservationIgnored private var destination = TextInserter.Destination(pid: nil)
    /// Updates password evidence until the recording ends.
    @ObservationIgnored private var focusTask: Task<Void, Never>?
    @ObservationIgnored var onError: ((DictationError) -> Void)?
    private static let log = Logger(subsystem: "io.github.garfield-oo7.Murmur", category: "dictation")

    // MARK: Hotkey events

    /// Returns true if the press started a session or was queued for immediate start once
    /// finalization completes; false if rejected (so the hotkey manager doesn't enter held state).
    @discardableResult
    func keyDown(holding modifiers: CGEventFlags = []) -> Bool {
        guard !isSuspended else { return false }
        guard testAudio != nil || AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            fail(.microphoneNotAllowed)
            return false
        }
        switch state {
        case .idle:
            pendingPress = nil
            keyIsDown = true
            hotkeyModifiers = modifiers
            targetApp = NSWorkspace.shared.frontmostApplication
            startSession()
            return true
        case .finalizing:
            guard !isPracticing else { return false }
            // Rapid chained press during finalization: queue it so it starts as soon as
            // the current dictation finishes instead of getting silently dropped.
            keyIsDown = true
            pendingPress = PendingPress(modifiers: modifiers, app: NSWorkspace.shared.frontmostApplication)
            typer?.hurry()
            return true
        case .starting, .listening:
            return false
        }
    }

    /// Maximum time a new session or restart will wait for a previous teardown to finish
    /// before proceeding (guards against a hung analyzer cancel blocking future dictations).
    private static let teardownTimeout: Duration = .seconds(3)

    /// Awaits `task` up to `teardownTimeout`, returning as soon as it finishes, the bound
    /// elapses, or the current task is cancelled — without blocking on a hung teardown.
    private static func awaitBounded(_ task: Task<Void, Never>?) async {
        guard let task else { return }
        var resumed = false
        var continuation: CheckedContinuation<Bool, Never>?
        var waiter: Task<Void, Never>?
        var timer: Task<Void, Never>?

        let finish: @MainActor (Bool) -> Void = { completed in
            guard !resumed else { return }
            resumed = true
            let c = continuation
            continuation = nil
            waiter?.cancel()
            timer?.cancel()
            c?.resume(returning: completed)
        }

        let completed = await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                if resumed {
                    cont.resume(returning: false)
                    return
                }
                continuation = cont
                waiter = Task {
                    await task.value
                    finish(true)
                }
                timer = Task {
                    try? await Task.sleep(for: teardownTimeout)
                    finish(false)
                }
            }
        } onCancel: {
            Task { @MainActor in
                finish(false)
            }
        }

        if !completed && !Task.isCancelled {
            log.error("previous teardown timed out after \(ms(teardownTimeout), privacy: .public); proceeding")
            task.cancel()
        }
    }

    private func awaitPreviousTeardown(_ task: Task<Void, Never>?) async {
        let oldTyper = teardownTyper
        await Self.awaitBounded(task)
        if let task, task.isCancelled {
            // Timed out or cancelled: ensure the old typer can never post another keystroke.
            oldTyper?.abort()
        }
        if teardownTask == task {
            teardownTask = nil
            teardownTyper = nil
        }
    }

    /// ⌫ while holding: throw away what's been said and start a new recording.
    func restart() {
        guard state == .starting || state == .listening, let old = session, !isRestarting else { return }
        Self.log.notice("restarted")
        isRestarting = true
        session = nil
        pill.listening() // bars wait for the new mic start
        focusTask?.cancel()
        let prevTeardown = teardownTask
        let prevTeardownTyper = teardownTyper
        let oldStart = startTask
        let oldTyper = typer
        typer = nil
        teardownTyper = oldTyper
        let task = Task {
            await Self.awaitBounded(prevTeardown)
            if prevTeardown?.isCancelled == true { prevTeardownTyper?.abort() }
            // Stop capture independently of erasing live text so a long erase never keeps the mic open.
            async let stopAudio: Void = {
                _ = await oldStart?.value
                await old.cancel()
            }()
            // The words typed so far go before the new recording types any.
            await oldTyper?.erase()
            await stopAudio
        }
        teardownTask = task
        Task {
            await self.awaitPreviousTeardown(task)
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

    /// How the user writes, from their own dictation history; it only breaks ties in `.voted`.
    private var wordModel: WordModel?
    private var wordModelBuilt: ContinuousClock.Instant?
    @ObservationIgnored private var wordModelTask: Task<Void, Never>?

    func invalidateWordModel() {
        wordModelTask?.cancel()
        wordModelTask = nil
        wordModel = nil
        wordModelBuilt = nil
    }

    func clearHistory() {
        history.clear()
        lastTranscript = nil
        if pill.phase == .recoverable { pill.finished() }
        invalidateWordModel()
    }

    /// Rebuilds the word model in the background, at most twice a day. The dictation being started
    /// uses the one already there.
    func refreshWordModel() {
        guard history.isEnabled, TranscriptionEngine.Kind.current == .voted else { return invalidateWordModel() }
        guard wordModelBuilt.map({ .now - $0 > .seconds(12 * 3600) }) ?? true else { return }
        wordModelBuilt = .now
        wordModelTask = Task { [weak self, history] in
            let entries = await history.entries()
            guard !Task.isCancelled else { return }
            let model = await Task.detached(priority: .utility) {
                WordModel(texts: entries.filter { $0.outcome == .inserted }.map(\.text))
            }.value
            guard !Task.isCancelled, history.isEnabled, TranscriptionEngine.Kind.current == .voted else { return }
            self?.wordModel = model
        }
    }

    private func startSession() {
        interruptedDuringFinish = false
        pressedAt = .now
        state = .starting
        lastError = nil
        meter.reset()
        pill.listening()

        refreshWordModel()
        let session = DictationSession(pressedAt: pressedAt, recognizer: recognizer, spares: spares, spareMicrophone: spareMicrophone,
                                       wordModel: wordModel,
                                       meter: meter, testAudio: testAudio)
        self.session = session
        destination = TextInserter.Destination(pid: targetApp?.processIdentifier)
        let typer = !isPracticing && insertsText && (typesLive ?? LiveTyper.isEnabled)
            ? LiveTyper(evidence: destination.evidence, suspendCancelKeys: suspendCancelKeys) : nil
        self.typer = typer
        if !isPracticing && wantsLiveText {
            session.onLiveText = { [weak self, weak session] settled, pending in
                // Only while the key is held: the release writes the final text itself.
                guard let self, let session, self.session === session, self.state != .finalizing else { return }
                typer?.show(settled: settled, pending: pending)
                if self.logsTranscripts { Self.log.notice("live: \(settled, privacy: .public) [\(pending, privacy: .public)]") }
            }
        }
        // Also with live typing off, for the password-field check at release.
        if !isPracticing { trackFocus(of: session, asksForTree: typer != nil) }
        // The mic needs ~0.25 s to deliver audio; the sound and the bars coming alive
        // mean "go ahead and speak".
        session.onMicLive = { [weak self, weak session] in
            guard let self, let session, self.session === session, self.state != .idle else { return }
            Sound.start.play()
            self.pill.micLive()
        }
        let prevTeardown = teardownTask
        startTask = Task {
            // Wait for any previous session's mic/typer teardown so rapid re-presses never race it.
            await self.awaitPreviousTeardown(prevTeardown)
            guard self.session === session else { return false }
            // Also when Esc or a tap ended the dictation before the mic turned out to be stuck.
            defer { self.relaunchIfMicrophoneStuck() }
            do {
                try await session.start()
            } catch {
                Self.log.error("start failed: \(error, privacy: .public)")
                // Cancelled or replaced meanwhile: the failure is no longer the user's concern.
                guard self.session === session else { return false }
                if let error = error as? DictationError { self.fail(error) } else { self.fail(message: error.localizedDescription) }
                self.reset()
                return false
            }
            // Released or cancelled while the mic was starting: those paths take over.
            if self.session === session, self.state == .starting { self.state = .listening }
            return true
        }
    }

    func keyUp() {
        keyIsDown = false
        if pendingPress != nil {
            pendingPress = nil
            return
        }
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
        let typer = self.typer
        Task {
            guard await startTask?.value == true, self.session === session else { return }
            let app = self.targetApp
            let sample = self.sampleReply
            let record = { (text: String, outcome: HistoryEntry.Outcome, error: String?) in
                guard sample == nil else { return }
                self.record(session, app: app, held: held, text: text, outcome: outcome, error: error,
                            insertionMs: outcome == .inserted ? Int((ContinuousClock.now - releasedAt) / .milliseconds(1)) : nil)
            }
            let text: String
            do {
                let recognized = try await session.finish()
                if let sample {
                    guard self.session === session else { return }
                    if !self.interruptedDuringFinish {
                        sample(Sample(text: recognized, engine: session.finalEngine,
                                      latencyMs: Int(session.timings.releaseToText / .milliseconds(1)),
                                      usedFallback: session.timings.localModelUsed == false))
                    }
                    self.pill.finished()
                    self.reset()
                    return
                }
                let destination = NSWorkspace.shared.frontmostApplication
                if destination?.processIdentifier == app?.processIdentifier {
                    text = WritingPreferences.apply(recognized, bundleID: app?.bundleIdentifier, live: typer != nil)
                } else {
                    text = recognized
                }
            } catch {
                Self.log.error("finish failed: \(error, privacy: .public)")
                record("", .failed, error.localizedDescription)
                await session.cancel()
                guard self.session === session else { return }
                if let error = error as? DictationError { self.fail(error) } else { self.fail(message: error.localizedDescription) }
                self.reset()
                return
            }
            self.logTimings(session.timings, held: held, engine: session.finalEngine)
            if self.interruptedDuringFinish || self.isSuspended {
                if !text.isEmpty {
                    self.lastTranscript = text
                    record(text, .notInserted, "Voice typing paused before insertion.")
                }
                self.pill.finished()
                self.reset()
                return
            }
            if text.isEmpty {
                Self.log.notice("no speech recognized")
            } else {
                self.lastTranscript = text
                if self.logsTranscripts { Self.log.notice("transcript: \(text, privacy: .public)") }
            }
            do {
                var didInsert = false
                var failureMessage: String?
                switch await typer?.finish(with: text) ?? .nothingTyped {
                case .written:
                    Self.log.notice("live words turned into the final text, key-up→done \(ms(.now - releasedAt), privacy: .public)")
                    if !text.isEmpty {
                        record(text, .inserted, nil)
                        didInsert = true
                    }
                    await self.logLanded(text, pid: app?.processIdentifier)
                case .leftAsIs(let reason):
                    let message = "The field changed while you spoke (\(reason)), so Murmur stopped correcting the words. The full text is in Murmur's menu."
                    if !text.isEmpty {
                        record(text, .notInserted, message)
                    }
                    failureMessage = message
                    await self.logLanded(text, pid: app?.processIdentifier)
                case .nothingTyped where !text.isEmpty && self.insertsText:
                    try await self.insert(text, holding: self.hotkeyModifiers, releasedAt: releasedAt, destination: self.destination)
                    record(text, .inserted, nil)
                    didInsert = true
                    await self.logLanded(text, pid: app?.processIdentifier)
                case .nothingTyped:
                    if !text.isEmpty { record(text, .notInserted, nil) }
                }
                if self.session === session {
                    if self.interruptedDuringFinish {
                        self.reset()
                    } else if let failureMessage {
                        // Never play happy "Pop" when text did not land; warn immediately.
                        // A press that is already waiting still starts: its words would be lost.
                        let waiting = self.pendingPress
                        self.fail(message: failureMessage, available: text)
                        self.pendingPress = waiting
                        self.reset()
                    } else {
                        if didInsert { Sound.stop.play() }
                        self.pill.finished()
                        self.reset()
                    }
                }
            } catch {
                record(text, .notInserted, self.interruptedDuringFinish ? "Voice typing paused before insertion." : error.localizedDescription)
                if self.session === session {
                    if !self.interruptedDuringFinish {
                        self.fail(message: error.localizedDescription, available: text)
                        if let error = error as? DictationError { self.onError?(error) }
                    }
                    self.reset()
                }
            }
            // Pick up vocabulary edits for next time (no-op if unchanged and still idle).
            if !self.isSuspended, self.state == .idle, TranscriptionEngine.Kind.current == .dictation {
                await self.recognizer.prepare(vocabulary: .load())
            }
        }
    }

    /// Esc while holding (or a too-short tap): throw the recording away.
    func cancel(quietly: Bool = false) {
        keyIsDown = false
        if pendingPress != nil {
            pendingPress = nil
            if !quietly {
                Sound.cancel.play()
                pill.cancelled()
            }
            return
        }
        if isRestarting {
            Sound.cancel.play()
            pill.cancelled()
            return
        }
        guard let session, state != .idle else { return }
        let oldTyper = typer
        oldTyper?.hurry()
        let oldStart = startTask
        let prevTeardown = teardownTask
        let prevTeardownTyper = teardownTyper
        typer = nil
        reset()
        if quietly {
            pill.finished()
        } else {
            Self.log.notice("cancelled")
            Sound.cancel.play()
            pill.cancelled()
        }
        teardownTyper = oldTyper
        teardownTask = Task {
            await Self.awaitBounded(prevTeardown)
            if prevTeardown?.isCancelled == true { prevTeardownTyper?.abort() }
            // Stop capture independently of erase so a long erase never leaves the mic running.
            async let stopAudio: Void = {
                _ = await oldStart?.value
                await session.cancel()
            }()
            await oldTyper?.erase()
            await stopAudio
        }
    }

    // MARK: Focus

    /// Reads every 0.5 s until the text is in which field has focus and whether it is a
    /// password field, for the check before writing, and where it is, for the pill. `asksForTree`: Electron apps and Firefox
    /// are asked to expose their text fields.
    private func trackFocus(of session: DictationSession, asksForTree: Bool) {
        focusTask?.cancel()
        focusTask = Task {
            while !Task.isCancelled {
                let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
                let followsField = self.pill.followsField
                let read = await Task.detached {
                    pid.flatMap { FocusedField.read(pid: $0, asksForTree: asksForTree, includeTextBox: followsField) }
                }.value
                guard !Task.isCancelled, self.session === session else { return }
                self.pill.follow(read?.textBox.flatMap { box in
                    NSScreen.screens.first.map {
                        PillPlacement.appKitRect(fromAccessibility: box, primaryScreenHeight: $0.frame.height)
                    }
                })
                var owner: pid_t = 0
                if let read, AXUIElementGetPid(read.element, &owner) == .success {
                    let field = TextInserter.Field(pid: owner, element: read.element)
                    if self.destination.field == nil, self.destination.pid == pid { self.destination.field = field }
                    self.destination.evidence.record(read.subrole, about: field)
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    // MARK: Helpers

    private func insert(_ text: String, holding: CGEventFlags, releasedAt: ContinuousClock.Instant,
                        destination: TextInserter.Destination) async throws {
        guard !interruptedDuringFinish && !isSuspended else { throw CancellationError() }
        let write = Task { [writeText] in
            try Task.checkCancellation()
            try await writeText(text, holding, releasedAt, destination)
        }
        pendingWrite = write
        defer { pendingWrite = nil }
        do {
            try await write.value
        } catch TextInserter.Failure.notTrusted {
            throw DictationError.accessibilityNotAllowed
        }
    }

    /// Self-test: whether the focused field ends with the text, once.
    private func logLanded(_ text: String, pid: pid_t?) async {
        guard logsTranscripts else { return }
        try? await Task.sleep(for: .milliseconds(500))
        let landed = await TextInserter.focusedTextForTesting(
            pid: pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier)
        let typed = LiveEdit.typeable(text)
        let matched = landed.map { $0.hasSuffix(typed) && $0.components(separatedBy: typed).count == 2 } ?? false
        Self.log.notice("focused text after insert (matched: \(matched ? "yes" : "no", privacy: .public)): \(landed ?? "(unreadable)", privacy: .public)")
    }

    private func record(_ session: DictationSession, app: NSRunningApplication?, held: Duration,
                        text: String, outcome: HistoryEntry.Outcome, error: String?, insertionMs: Int?) {
        history.record(HistoryEntry(
            app: app?.localizedName, bundleID: app?.bundleIdentifier,
            heard: session.heard, text: text, outcome: outcome, error: error,
            heldSeconds: held / .seconds(1),
            latencyMs: Int(session.timings.releaseToText / .milliseconds(1)), insertionMs: insertionMs,
            engine: session.finalEngine.rawValue))
    }

    /// Whether a dictation shows or types its words while they are spoken.
    private var wantsLiveText: Bool { (insertsText || logsTranscripts) && (typesLive ?? LiveTyper.isEnabled) }

    /// Makes the next dictation's recognizers, or drops ones another engine left behind. Called
    /// at launch, when a dictation ends and when the engine changes. A press that comes first, or
    /// after a vocabulary or live-typing change, builds its own as before.
    func prepareSpare() async {
        guard !embedded, !isSuspended, SpareRecognizers.isOn else {
            spareMicrophone.release()
            return spares.release()
        }
        guard state == .idle else { return }
        let vocabulary = Vocabulary.load()
        await spares.prepare(.init(vocabulary: vocabulary, live: wantsLiveText), vocabulary: vocabulary)
        // Not before the previous dictation's microphone is off; another may end while waiting.
        var ended: Task<Void, Never>?
        while let task = teardownTask, task != ended {
            await task.value
            ended = task
        }
        guard state == .idle else { return }
        guard testAudio == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let waiting = spares.waiting else { return spareMicrophone.release() }
        // One that gets stuck is no reason to relaunch before the next dictation: at launch, that
        // could repeat for ever with nobody there.
        await spareMicrophone.prepare { EngineSource(module: waiting.module, format: waiting.format, meter: meter) }
    }

    private func reset() {
        session = nil
        typer = nil
        sampleReply = nil
        state = .idle
        if isSuspended { recognizer.release() }
        focusTask?.cancel()
        if let pending = pendingPress, keyIsDown {
            pendingPress = nil
            hotkeyModifiers = pending.modifiers
            targetApp = NSWorkspace.shared.frontmostApplication ?? pending.app
            startSession()
        } else {
            onIdle?()
            Task { await prepareSpare() }
        }
        relaunchIfMicrophoneStuck()
    }

    /// Nothing but quitting ends a stuck mic opening, so Murmur reopens itself once it has been
    /// idle for a while. Not if that would lose the last text, which the menu then has alone.
    private func relaunchIfMicrophoneStuck() {
        guard !embedded, EngineSource.hasStuckOpening else { return }
        relaunchTask?.cancel()
        relaunchTask = Task {
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, state == .idle, EngineSource.hasStuckOpening,
                  lastTranscript == nil || history.isEnabled else { return }
            Self.log.notice("relaunching to end a stuck mic opening")
            SingleInstance.quitAndRelaunchNormally()
        }
    }

    private func fail(_ error: DictationError) {
        fail(message: error.localizedDescription)
        onError?(error)
    }

    private func fail(message: String, available text: String? = nil) {
        pendingPress = nil
        lastError = message
        Sound.cancel.play()
        pill.failed(available: text)
    }

    private func logTimings(_ t: DictationSession.Timings, held: Duration, engine: TranscriptionEngine.Kind) {
        Self.log.notice("""
            dictation: held \(ms(held), privacy: .public), source \(t.source, privacy: .public), \
            engine \(engine.rawValue, privacy: .public), fallback \(t.localModelUsed == false, privacy: .public), \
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
            release→text \(ms(t.releaseToText), privacy: .public), \
            quiet before release \(t.quietAtEnd.map(ms) ?? "–", privacy: .public)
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
        guard MurmurPreferences.shared.object(forKey: "playSounds") as? Bool ?? true else { return }
        NSSound(named: rawValue)?.play()
    }
}
