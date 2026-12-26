import AppKit
import Carbon

/// A clean tap needs both edges of one physical Shift. A second press on its
/// own must never fire the shortcut, since the user may be typing a capital.
struct DoubleShiftGesture {
    struct Context: Equatable {
        let pid: pid_t
        let focus: CFHashCode?
        let activity: UInt32
    }

    private var context: Context?
    private var down: (key: UInt16, time: TimeInterval)?
    private var first: (down: TimeInterval, up: TimeInterval)?

    mutating func reset() { self = Self() }

    mutating func receive(key: UInt16, flags: NSEvent.ModifierFlags,
                          time: TimeInterval, context: Context?) -> Bool {
        let modifiers = flags.intersection(.deviceIndependentFlagsMask)
        guard let context, key == kVK_Shift || key == kVK_RightShift,
              modifiers == .shift || modifiers.isEmpty else {
            reset()
            return false
        }
        if self.context != context { reset() }
        if modifiers == .shift {
            // A second Shift held simultaneously is a chord, not a tap.
            guard down == nil else { reset(); return false }
            if let first, time <= first.up || time - first.up > 0.32 { self.first = nil }
            self.context = context
            down = (key, time)
            return false
        }

        guard let down, down.key == key, time > down.time, time - down.time <= 0.24 else {
            reset()
            return false
        }
        self.down = nil
        if let first, time - first.down <= 0.6 {
            reset()
            return true
        }
        first = (down.time, time)
        return false
    }
}

@MainActor
final class DoubleShift {
    private let action: () -> Void
    private var monitor: Any?
    private var gesture = DoubleShiftGesture()

    init(action: @escaping () -> Void) { self.action = action }

    @discardableResult
    func start() -> Bool {
        guard AXIsProcessTrusted() else { stop(); return false }
        if monitor != nil { return true }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated { self?.receive(event) }
        }
        return monitor != nil
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        gesture.reset()
    }

    private func receive(_ event: NSEvent) {
        guard monitor != nil,
              event.keyCode == kVK_Shift || event.keyCode == kVK_RightShift,
              !IsSecureEventInputEnabled(), AXIsProcessTrusted(), NSEvent.pressedMouseButtons == 0,
              let app = NSWorkspace.shared.frontmostApplication else {
            gesture.reset()
            return
        }

        // Quartz counts modifier changes separately. These counters catch a
        // typed letter or a click without subscribing to any keys or text.
        let events: [CGEventType] = [.keyDown, .keyUp, .leftMouseDown, .rightMouseDown,
                                     .otherMouseDown, .scrollWheel]
        let activity = events.reduce(UInt32.zero) {
            $0 &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: $1)
        }
        let pid = app.processIdentifier
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.04)
        let focus = FocusedText.focusedElement(in: application).map { CFHash($0) }
        let context = DoubleShiftGesture.Context(pid: pid, focus: focus, activity: activity)
        if gesture.receive(key: event.keyCode, flags: event.modifierFlags,
                           time: event.timestamp, context: context),
           !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
            action()
        }
    }
}
