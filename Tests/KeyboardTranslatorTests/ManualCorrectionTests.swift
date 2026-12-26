import AppKit
import LayoutCore
import Testing
@testable import KeyboardTranslator

/// The editor is never attached to a window. Only synthetic strings and local
/// NSTextView accessibility methods are used, with no keyboard events posted.
@MainActor
private final class ManualEditor {
    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
    var focused = true
    var writes = 0
    var reads: [NSRange] = []
    var afterSelect: (() -> Void)?
    var write: ((String) -> Bool)?

    init(_ text: String, _ range: NSRange) {
        view.isRichText = false
        view.isEditable = true
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.string = text
        view.setSelectedRange(range)
    }

    func execute() async -> TypingLayout? {
        let access = ManualCorrection.Access(
            cursor: { [self] in
                let range = view.accessibilitySelectedTextRange()
                return TextCursor(count: view.accessibilityNumberOfCharacters(),
                                  offset: range.location, selection: range.length)
            },
            read: { [self] range in
                reads.append(range)
                return view.accessibilityString(for: range)
            },
            select: { [self] range in
                view.setAccessibilitySelectedTextRange(range)
                afterSelect?()
                return view.accessibilitySelectedTextRange() == range
            },
            prepare: { [self] text in
                return { [self] in
                    writes += 1
                    if let write { return write(text) }
                    view.setAccessibilitySelectedText(text)
                    return true
                }
            }
        )
        return await withCheckedContinuation { continuation in
            ManualCorrection.apply(using: access, stillFocused: { self.focused }) {
                continuation.resume(returning: $0)
            }
        }
    }
}

@MainActor
struct ManualCorrectionTests {
    @Test func selectionOverridesPrefixAndRemainsSelected() async {
        let prefix = "⚡️ before "
        let input = "Ghbdtn Руддщ!"
        let selection = NSRange(location: prefix.utf16.count, length: input.utf16.count)
        let editor = ManualEditor(prefix + input + " after", selection)
        let layout = await editor.execute()
        #expect(layout == .english)
        #expect(editor.view.string == prefix + "Привет Hello! after")
        #expect(editor.view.selectedRange() == selection)
        #expect(editor.reads.allSatisfy { $0 == selection })
        #expect(editor.writes == 1)
    }

    @Test func caretConvertsLongMultilinePrefixOnlyAndIsReversible() async {
        let input = String(repeating: "🦊 Ghbdtn\n", count: 80)
        let suffix = "Не менять этот текст"
        let caret = NSRange(location: input.utf16.count, length: 0)
        let editor = ManualEditor(input + suffix, caret)
        let first = await editor.execute()
        #expect(first == .russian)
        #expect(editor.view.string == String(repeating: "🦊 Привет\n", count: 80) + suffix)
        #expect(editor.view.selectedRange() == caret)
        let second = await editor.execute()
        #expect(second == .english)
        #expect(editor.view.string == input + suffix)
        #expect(editor.view.selectedRange() == caret)
        #expect(editor.reads.allSatisfy { $0.location == 0 && $0.length == caret.location })
        #expect(editor.writes == 2)
    }

    @Test func noOpRangesDoNotWrite() async {
        for (text, offset) in [("ghbdtn", 0), ("123!", 4), ("hi\u{FFFC}", 3)] {
            let caret = NSRange(location: offset, length: 0)
            let editor = ManualEditor(text, caret)
            let result = await editor.execute()
            #expect(result == nil)
            #expect(editor.writes == 0)
            #expect(editor.view.string == text)
            #expect(editor.view.selectedRange() == caret)
        }
    }

    @Test func focusLossAndConflictingEditAbortBeforeInput() async {
        let caret = NSRange(location: 3, length: 0)
        let stale = ManualEditor("ghb rest", caret)
        stale.afterSelect = { [weak stale] in stale?.focused = false }
        let unfocused = await stale.execute()
        #expect(unfocused == nil)
        #expect(stale.writes == 0)
        let changed = ManualEditor("ghb rest", caret)
        changed.afterSelect = { [weak changed] in
            changed?.view.string = "zzz rest"
            changed?.view.setSelectedRange(NSRange(location: 0, length: 3))
        }
        let conflict = await changed.execute()
        #expect(conflict == nil)
        #expect(changed.writes == 0)
        #expect(changed.view.string == "zzz rest")
    }

    @Test func delayedWriteIsVerifiedOnlyOnce() async {
        let caret = NSRange(location: 3, length: 0)
        let editor = ManualEditor("ghb rest", caret)
        editor.write = { [weak editor] replacement in
            DispatchQueue.main.async {
                editor?.view.setAccessibilitySelectedText(replacement)
            }
            return true
        }
        let result = await editor.execute()
        #expect(result == .russian)
        #expect(editor.view.string == "при rest")
        #expect(editor.view.selectedRange() == caret)
        #expect(editor.writes == 1)
    }

    @Test func failedOrUnconfirmedWritesNeverRetryOrLeaveASelection() async {
        for accepted in [false, true] {
            let caret = NSRange(location: 3, length: 0)
            let editor = ManualEditor("ghb rest", caret)
            editor.write = { _ in accepted }
            let result = await editor.execute()
            #expect(result == nil)
            #expect(editor.view.string == "ghb rest")
            #expect(editor.view.selectedRange() == caret)
            #expect(editor.writes == 1)
        }
    }

    @Test func fallbackAllowsSpacesButNeverSubmitsControlKeys() {
        #expect(FocusedText.unicodeEvents("Привет Hello", manual: true) != nil)
        #expect(FocusedText.unicodeEvents("Привет\nHello", manual: true) == nil)
        #expect(FocusedText.unicodeEvents("Привет\tHello", manual: true) == nil)
    }
}
