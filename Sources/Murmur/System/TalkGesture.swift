import Foundation

/// Physical key state and recording state differ while latched, or when a key repeats after Esc.
struct TalkGesture {
    enum Event { case press, release, lock, toggle, finish, cancel, stopped }
    enum Action { case start, finish, cancel, none }

    private(set) var keyDown = false
    private(set) var recording = false
    private(set) var handsFree = false
    private var began = ContinuousClock.now
    private var lastTap: ContinuousClock.Instant?

    mutating func handle(_ event: Event, now: ContinuousClock.Instant = .now, shortcuts: Bool = true) -> Action {
        switch event {
        case .press:
            guard !keyDown else { return .none }
            keyDown = true
            if handsFree { return end(.finish) }
            handsFree = shortcuts && lastTap.map { now - $0 <= .milliseconds(350) } == true
            lastTap = nil
            recording = true
            began = now
            return .start
        case .release:
            guard keyDown else { return .none }
            keyDown = false
            guard recording, !handsFree else { return .none }
            recording = false
            lastTap = shortcuts && now - began < DictationController.minimumHold ? now : nil
            return .finish
        case .lock:
            if recording, keyDown, shortcuts { handsFree = true }
            return .none
        case .toggle:
            if recording { return end(.finish) }
            guard !keyDown else { return .none }
            lastTap = nil
            recording = true
            handsFree = true
            return .start
        case .finish: return end(.finish)
        case .cancel: return end(.cancel)
        case .stopped: return end(.none)
        }
    }

    private mutating func end(_ action: Action) -> Action {
        guard recording else { return .none }
        recording = false
        handsFree = false
        lastTap = nil
        return action
    }
}
