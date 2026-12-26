import AppKit
import Carbon
import Testing
@testable import KeyboardTranslator

/// Synthetic modifier transitions only. No monitor, AX access or keyboard events.
struct DoubleShiftTests {
    private typealias Context = DoubleShiftGesture.Context
    private let normal = Context(pid: 8, focus: 41, activity: 3)
    private let left = UInt16(kVK_Shift)
    private let right = UInt16(kVK_RightShift)

    private func tap(_ gesture: inout DoubleShiftGesture, _ key: UInt16, at time: TimeInterval,
                     duration: TimeInterval = 0.06, context: Context? = nil) -> Bool {
        let pressed = gesture.receive(key: key, flags: .shift, time: time, context: context ?? normal)
        #expect(!pressed)
        return gesture.receive(key: key, flags: [], time: time + duration, context: context ?? normal)
    }

    @Test func firesOnceOnSecondReleaseWithEitherShift() {
        for a in [left, right] {
            for b in [left, right] {
                var gesture = DoubleShiftGesture()
                #expect(!tap(&gesture, a, at: 1))
                #expect(tap(&gesture, b, at: 1.16))
                #expect(!tap(&gesture, a, at: 1.3))
            }
        }
    }

    @Test func rejectsSlowPairsAndLongHolds() {
        var gesture = DoubleShiftGesture()
        #expect(!tap(&gesture, left, at: 1))
        #expect(!tap(&gesture, left, at: 1.5))
        #expect(!tap(&gesture, left, at: 1.65, duration: 0.3))
        #expect(!tap(&gesture, left, at: 2))
        #expect(!tap(&gesture, left, at: 2.4, duration: 0.23))
    }

    @Test func interveningKeyboardOrMouseActivityAndFocusChangesCancel() {
        for changed in [Context(pid: 8, focus: 41, activity: 4),
                        Context(pid: 9, focus: 41, activity: 3),
                        Context(pid: 8, focus: 42, activity: 3)] {
            var gesture = DoubleShiftGesture()
            #expect(!tap(&gesture, left, at: 1))
            #expect(!tap(&gesture, left, at: 1.2, context: changed))
            #expect(tap(&gesture, right, at: 1.4, context: changed))
        }
    }

    @Test func uppercaseTypingDuringEitherTapDoesNotSwitch() {
        let typed = Context(pid: 8, focus: 41, activity: 5)
        for second in [false, true] {
            var gesture = DoubleShiftGesture()
            if second { #expect(!tap(&gesture, left, at: 0.8)) }
            #expect(gesture.receive(key: left, flags: .shift, time: 1, context: normal) == false)
            #expect(gesture.receive(key: left, flags: [], time: 1.1, context: typed) == false)
            #expect(!tap(&gesture, right, at: 1.2, context: typed))
        }
    }

    @Test func rejectsChordsOtherModifiersAndMismatchedReleases() {
        var gesture = DoubleShiftGesture()
        for other in [NSEvent.ModifierFlags.command, .option, .control, .function, .capsLock] {
            #expect(!tap(&gesture, left, at: 1))
            #expect(gesture.receive(key: left, flags: [.shift, other], time: 1.15, context: normal) == false)
            #expect(gesture.receive(key: left, flags: [], time: 1.2, context: normal) == false)
        }
        #expect(gesture.receive(key: left, flags: .shift, time: 2, context: normal) == false)
        #expect(gesture.receive(key: right, flags: .shift, time: 2.01, context: normal) == false)
        #expect(gesture.receive(key: right, flags: .shift, time: 2.02, context: normal) == false)
        #expect(gesture.receive(key: left, flags: [], time: 2.03, context: normal) == false)
        #expect(!tap(&gesture, right, at: 2.1))
        #expect(gesture.receive(key: UInt16(kVK_Command), flags: .command, time: 2.2, context: normal) == false)
        #expect(!tap(&gesture, right, at: 2.3))
    }

    @Test func disablingOrLosingAccessClearsTheFirstTap() {
        var gesture = DoubleShiftGesture()
        #expect(!tap(&gesture, left, at: 1))
        gesture.reset()
        #expect(!tap(&gesture, left, at: 1.15))
        #expect(gesture.receive(key: left, flags: [], time: 1.25, context: nil) == false)
        #expect(!tap(&gesture, right, at: 1.3))
    }
}
