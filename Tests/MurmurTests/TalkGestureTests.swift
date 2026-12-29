import Foundation
import Testing
@testable import MurmurKit

@MainActor struct TalkGestureTests {
    @Test func aNormalHoldNeverTurnsTheNextPressIntoHandsFree() {
        var gesture = TalkGesture()
        let t = ContinuousClock.now
        #expect(gesture.handle(.press, now: t) == .start)
        #expect(gesture.handle(.press, now: t + .milliseconds(500)) == .none)
        #expect(gesture.handle(.release, now: t + .seconds(1)) == .finish)
        #expect(gesture.handle(.press, now: t + .milliseconds(1050)) == .start)
        #expect(!gesture.handsFree)
        #expect(gesture.handle(.release, now: t + .seconds(2)) == .finish)
    }

    @Test func doubleTapStaysOnUntilTheNextDistinctPress() {
        var gesture = TalkGesture()
        let t = ContinuousClock.now
        #expect(gesture.handle(.press, now: t) == .start)
        #expect(gesture.handle(.release, now: t + .milliseconds(60)) == .finish)
        #expect(gesture.handle(.stopped) == .none)
        #expect(gesture.handle(.press, now: t + .milliseconds(180)) == .start)
        #expect(gesture.handsFree)
        #expect(gesture.handle(.release) == .none)
        #expect(gesture.recording)
        #expect(gesture.handle(.press) == .finish)
        #expect(gesture.handle(.press) == .none)
        #expect(gesture.handle(.release) == .none)
        #expect(!gesture.recording && !gesture.handsFree)
    }

    @Test func spaceLocksButCancelAndLateReleaseCannotRestart() {
        var gesture = TalkGesture()
        #expect(gesture.handle(.press) == .start)
        #expect(gesture.handle(.lock) == .none)
        #expect(gesture.handsFree)
        #expect(gesture.handle(.cancel) == .cancel)
        #expect(gesture.handle(.press) == .none)
        #expect(gesture.handle(.release) == .none)
        #expect(gesture.handle(.press) == .start)
        #expect(!gesture.handsFree)
    }

    @Test func disabledOrLateSecondTapRemainsHoldToTalk() {
        let t = ContinuousClock.now
        for enabled in [false, true] {
            var gesture = TalkGesture()
            _ = gesture.handle(.press, now: t)
            _ = gesture.handle(.release, now: t + .milliseconds(70))
            _ = gesture.handle(.press, now: t + .milliseconds(enabled ? 500 : 140), shortcuts: enabled)
            #expect(!gesture.handsFree)
        }
    }

    @Test func failedStartAndRepeatedButtonsNeverSubmitTwice() {
        var gesture = TalkGesture()
        #expect(gesture.handle(.toggle) == .start)
        #expect(gesture.handle(.stopped) == .none)
        #expect(!gesture.handsFree)
        #expect(gesture.handle(.toggle) == .start)
        #expect(gesture.handle(.finish) == .finish)
        #expect(gesture.handle(.finish) == .none)
        #expect(gesture.handle(.cancel) == .none)
    }
}
