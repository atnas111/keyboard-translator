import AppKit
import Carbon
import LayoutCore

/// An explicit command may address more than the live detector's active word.
/// Only the selection or the range ending at the caret is read and replaced.
@MainActor
enum ManualCorrection {
    static func perform(in editor: FocusedText, targetPID: pid_t,
                        stillFocused: @escaping () -> Bool,
                        completion: @escaping (TypingLayout?) -> Void) {
        let focused = {
            !IsSecureEventInputEnabled() &&
                NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID && stillFocused()
        }
        let access = Access(
            cursor: editor.cursor,
            read: { editor.text(at: $0.location, length: $0.length, limit: $0.length) },
            select: { editor.select($0.location, length: $0.length) },
            prepare: { editor.prepareManualWrite($0, targetPID: targetPID) }
        )
        apply(using: access, stillFocused: focused, completion: completion)
    }

    /// The same transaction can run against an unattached NSTextView in tests.
    struct Access {
        let cursor: () -> TextCursor?
        let read: (NSRange) -> String?
        let select: (NSRange) -> Bool
        /// Preflight before selecting. A submitted write may complete asynchronously.
        let prepare: (String) -> (() -> Bool)?
    }

    private struct Edit {
        let initial: TextCursor
        let range: NSRange
        let sourceID: Int
        let resultID: Int
        let layout: TypingLayout

        var selected: TextCursor {
            TextCursor(count: initial.count, offset: range.location, selection: range.length)
        }

        var collapsed: TextCursor {
            TextCursor(count: initial.count, offset: NSMaxRange(range), selection: 0)
        }

        func restore(_ access: Access, from current: TextCursor, ifFocused: () -> Bool) -> Bool {
            guard ifFocused(), access.cursor() == current else { return false }
            if current == initial { return true }
            guard current == selected || current == collapsed,
                  access.select(NSRange(location: initial.offset, length: initial.selection)) else { return false }
            return ifFocused() && access.cursor() == initial
        }
    }

    static func apply(using access: Access, stillFocused: @escaping () -> Bool,
                      completion: @escaping (TypingLayout?) -> Void) {
        guard stillFocused(), let initial = access.cursor(), initial.offset >= 0,
              initial.offset <= initial.count, initial.selection >= 0,
              initial.selection <= initial.count - initial.offset else { return completion(nil) }
        let range = initial.selection > 0
            ? NSRange(location: initial.offset, length: initial.selection)
            : NSRange(location: 0, length: initial.offset)
        guard range.length > 0, let original = access.read(range), original.utf16.count == range.length,
              !original.contains("\u{FFFC}"), // A plain string cannot preserve an embedded attachment.
              let layout = KeyboardMapping.targetLayout(afterSwapping: original) else { return completion(nil) }
        let replacement = KeyboardMapping.swapLayouts(original)
        guard original != replacement, replacement.utf16.count == range.length,
              let submit = access.prepare(replacement), stillFocused(), access.cursor() == initial
        else { return completion(nil) }

        let edit = Edit(initial: initial, range: range, sourceID: original.hashValue,
                        resultID: replacement.hashValue, layout: layout)
        if initial.selection == 0, !access.select(range) { return completion(nil) }
        guard stillFocused(), access.cursor() == edit.selected, let selected = access.read(range),
              selected.utf16.elementsEqual(original.utf16), stillFocused(), access.cursor() == edit.selected,
              submit() else {
            if stillFocused(), access.cursor() == edit.selected, access.read(range) == original {
                _ = edit.restore(access, from: edit.selected, ifFocused: stillFocused)
            }
            return completion(nil)
        }
        // Never capture the selected strings or the submission in a retry.
        verify(edit, using: access, delays: [12, 30, 70], stillFocused: stillFocused, completion: completion)
    }

    /// Read-only retries for delayed editors. Do not retry the input itself.
    private static func verify(_ edit: Edit, using access: Access, delays: ArraySlice<Int>,
                               stillFocused: @escaping () -> Bool,
                               completion: @escaping (TypingLayout?) -> Void) {
        guard stillFocused(), let current = access.cursor(), current == edit.selected || current == edit.collapsed
        else { return completion(nil) }
        let actual = access.read(edit.range)?.hashValue
        if actual == edit.resultID {
            return completion(edit.restore(access, from: current, ifFocused: stillFocused) ? edit.layout : nil)
        }
        if let delay = delays.first, actual == nil || actual == edit.sourceID {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) {
                verify(edit, using: access, delays: delays.dropFirst(), stillFocused: stillFocused, completion: completion)
            }
            return
        }
        if current == edit.selected, actual == edit.sourceID {
            _ = edit.restore(access, from: current, ifFocused: stillFocused)
        }
        completion(nil)
    }
}

private extension FocusedText {
    /// Prefer the native range replacement for arbitrary Unicode and multiline
    /// text. For a read-only AXSelectedText only allow one complete event pair.
    @MainActor
    func prepareManualWrite(_ text: String, targetPID: pid_t) -> (() -> Bool)? {
        guard let writable = Self.canWrite(kAXSelectedTextAttribute, on: element) else { return nil }
        if writable {
            return {
                let status = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString,
                                                          text as CFString)
                return status == .success || status == .cannotComplete
            }
        }
        guard ownerPID == targetPID, CGPreflightPostEventAccess(),
              let (down, up) = Self.unicodeEvents(text, manual: true) else { return nil }
        return {
            guard !IsSecureEventInputEnabled(), ownerPID == targetPID,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID else { return false }
            down.postToPid(targetPID)
            up.postToPid(targetPID)
            return true
        }
    }
}
