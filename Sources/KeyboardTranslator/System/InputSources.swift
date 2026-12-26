import Carbon
import LayoutCore

/// Only switch between the two layouts whose physical mappings we know.
enum InputSources {
    static var current: TypingLayout? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return layout(of: source)
    }

    static func enabled(_ layout: TypingLayout) -> TISInputSource? {
        guard let list = TISCreateInputSourceList(nil, false)?.takeRetainedValue() else { return nil }
        return (list as! [TISInputSource]).first { self.layout(of: $0) == layout }
    }

    private static func layout(of source: TISInputSource) -> TypingLayout? {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        switch Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String {
        case "com.apple.keylayout.ABC": return .english
        case "com.apple.keylayout.Russian": return .russian
        default: return nil
        }
    }
}

/// Register a single Carbon shortcut only while there is an undoable correction.
/// No event tap or permission to listen to all keyboard events is needed.
@MainActor
final class UndoShortcut {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
    }

    func register() -> Bool {
        guard hotKey == nil else { return true }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let target = GetApplicationEventTarget()
        let status = InstallEventHandler(target, { _, event, context in
            var id = EventHotKeyID()
            guard let event, let context,
                  GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                    EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x4B545255, id.id == 1 else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated {
                Unmanaged<UndoShortcut>.fromOpaque(context).takeUnretainedValue().action()
            }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return false }
        let id = EventHotKeyID(signature: 0x4B545255, id: 1) // KTRU
        guard RegisterEventHotKey(UInt32(kVK_ANSI_Z), UInt32(controlKey | optionKey), id,
                                  target, 0, &hotKey) == noErr else {
            unregister()
            return false
        }
        return true
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        self.hotKey = nil
        self.handler = nil
    }
}
