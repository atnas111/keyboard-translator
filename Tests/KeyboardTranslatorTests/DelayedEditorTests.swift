import Foundation
import LayoutCore
import Testing
@testable import KeyboardTranslator

/// Simulates browser IPC. A successful setter only queues a change; the
/// next AX read can still describe the previous selection or no cursor.
@MainActor
private final class DelayedEditor {
    enum Submission { case collapse, keepSelected, reject, ignore }

    var text = "ghbdtn tail"
    var selection = NSRange(location: 6, length: 0)
    var submission: Submission = .collapse
    var focused = true
    var ownsEdit = true
    var missingCursorAfterSelection = false
    var missingCursorAfterSubmission = false
    var staleSelectionReads = 0
    var missingTextReads = 0
    var onSelection: ((DelayedEditor) -> Void)?
    private var cursorUnavailable = false
    private(set) var selections: [NSRange] = []
    private(set) var writes = 0

    private func requestSelection(_ range: NSRange) -> Bool {
        selections.append(range)
        cursorUnavailable = missingCursorAfterSelection
        DispatchQueue.main.async { [self] in
            cursorUnavailable = false
            selection = range
            onSelection?(self)
        }
        return true
    }

    private func submit(_ replacement: String) -> Bool {
        writes += 1
        guard submission != .reject else { return false }
        guard submission != .ignore else { return true }
        let range = selection
        #expect((text as NSString).substring(with: range) == "ghbdtn")
        cursorUnavailable = missingCursorAfterSubmission
        DispatchQueue.main.async { [self] in
            cursorUnavailable = false
            text = (text as NSString).replacingCharacters(in: range, with: replacement)
            if submission == .collapse {
                selection = NSRange(location: NSMaxRange(range), length: 0)
            }
        }
        return true
    }

    func run() async -> TypingLayout? {
        let access = ManualCorrection.Access(
            cursor: { [self] in
                guard !cursorUnavailable else { return nil }
                if staleSelectionReads > 0, selection.length > 0 {
                    staleSelectionReads -= 1
                    return TextCursor(count: text.utf16.count, offset: NSMaxRange(selection), selection: 0)
                }
                return TextCursor(count: text.utf16.count, offset: selection.location, selection: selection.length)
            },
            read: { [self] range in
                if missingTextReads > 0, selection.length > 0 {
                    missingTextReads -= 1
                    return nil
                }
                guard NSMaxRange(range) <= text.utf16.count else { return nil }
                return (text as NSString).substring(with: range)
            },
            select: requestSelection,
            prepare: { [self] replacement in { self.submit(replacement) } }
        )
        let result: TypingLayout? = await withCheckedContinuation { continuation in
            ManualCorrection.apply(using: access, stillFocused: { self.focused && self.ownsEdit }) {
                continuation.resume(returning: $0)
            }
        }
        // Drain already accepted UI changes. An early failure must not look
        // correct only because the delayed selection has yet to become visible.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        return result
    }
}

@MainActor
struct DelayedEditorTests {
    @Test func lateSelectionIsCollapsedWithoutAnOutOfDateWrite() async {
        let editor = DelayedEditor()
        editor.staleSelectionReads = 7
        let result = await editor.run()
        #expect(result == nil)
        #expect(editor.writes == 0)
        #expect(editor.text == "ghbdtn tail")
        #expect(editor.selection == NSRange(location: 6, length: 0))
    }

    @Test func waitsForRangeContentsAfterTheSelectionArrives() async {
        let editor = DelayedEditor()
        editor.missingTextReads = 2
        let result = await editor.run()
        #expect(result == .russian)
        #expect(editor.writes == 1)
        #expect(editor.text == "привет tail")
    }

    @Test func waitsForSelectionAndRestoresCaretWhenEditorKeepsReplacementSelected() async {
        let editor = DelayedEditor()
        editor.submission = .keepSelected
        let initial = editor.selection
        let result = await editor.run()
        #expect(result == .russian)
        #expect(editor.text == "привет tail")
        #expect(editor.selection == initial)
        #expect(editor.writes == 1)
    }

    @Test func waitsForOriginalSelectionToBeRestoredAfterBrowserCollapsesIt() async {
        let editor = DelayedEditor()
        editor.text = "🦊 ghbdtn tail"
        let original = NSRange(location: 3, length: 6)
        editor.selection = original
        let result = await editor.run()
        #expect(result == .russian)
        #expect(editor.text == "🦊 привет tail")
        #expect(editor.selection == original)
        #expect(editor.writes == 1)
    }

    @Test func temporarilyMissingCursorDoesNotResendOrAbandonTheChange() async {
        let editor = DelayedEditor()
        editor.missingCursorAfterSelection = true
        editor.missingCursorAfterSubmission = true
        let result = await editor.run()
        #expect(result == .russian)
        #expect(editor.text == "привет tail")
        #expect(editor.writes == 1)
        #expect(editor.selection == NSRange(location: 6, length: 0))
    }

    @Test func selectionArrivesAfterFocusChangeOrCancellation() async {
        for cancel in [false, true] {
            let editor = DelayedEditor()
            editor.onSelection = { host in
                if cancel { host.ownsEdit = false } else { host.focused = false }
            }
            let result = await editor.run()
            #expect(result == nil)
            #expect(!editor.focused || !editor.ownsEdit)
            #expect(editor.writes == 0)
            #expect(editor.selections.count == 1)
        }
    }

    @Test func changedTextAtTheSameOffsetsIsNeverReplaced() async {
        let editor = DelayedEditor()
        editor.onSelection = { $0.text = "second tail" }
        let result = await editor.run()
        #expect(result == nil)
        #expect(editor.writes == 0)
        #expect(editor.text == "second tail")
        #expect(editor.selections.count == 1)
    }

    @Test func rejectedOrUnconfirmedSubmissionRestoresCaretWithoutResubmitting() async {
        for mode in [DelayedEditor.Submission.reject, .ignore] {
            let editor = DelayedEditor()
            editor.submission = mode
            let original = editor.selection
            let result = await editor.run()
            #expect(result == nil)
            #expect(editor.text == "ghbdtn tail")
            #expect(editor.selection == original)
            #expect(editor.writes == 1)
        }
    }
}
