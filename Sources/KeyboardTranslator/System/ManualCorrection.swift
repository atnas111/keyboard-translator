import AppKit
import Carbon
import LayoutCore

@MainActor
enum ManualCorrection {
    typealias Access = EditorReplacement.Access

    static func perform(in editor: FocusedText, targetPID: pid_t,
                        stillFocused: @escaping () -> Bool,
                        completion: @escaping (TypingLayout?) -> Void) {
        apply(using: .live(editor, pid: targetPID, manual: true), stillFocused: {
            !IsSecureEventInputEnabled() &&
                NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID && stillFocused()
        }, completion: completion)
    }

    /// Only the explicit shortcut may address more than the active word.
    static func apply(using access: Access, stillFocused: @escaping () -> Bool,
                      completion: @escaping (TypingLayout?) -> Void) {
        guard stillFocused(), let initial = access.cursor(), initial.offset >= 0,
              initial.offset <= initial.count, initial.selection >= 0,
              initial.selection <= initial.count - initial.offset else { return completion(nil) }
        let range = initial.selection > 0
            ? NSRange(location: initial.offset, length: initial.selection)
            : NSRange(location: 0, length: initial.offset)
        guard range.length > 0, let original = access.read(range), original.utf16.count == range.length,
              !original.contains("\u{FFFC}"), // Replacing attachments as plain text loses data.
              let layout = KeyboardMapping.targetLayout(afterSwapping: original) else { return completion(nil) }

        let edit = EditorReplacement(using: access, at: initial, range: range, original: original,
                                     replacement: KeyboardMapping.swapLayouts(original), isCurrent: stillFocused)
        Task { @MainActor in
            let success = await edit.run()
            completion(success ? layout : nil)
        }
    }
}
