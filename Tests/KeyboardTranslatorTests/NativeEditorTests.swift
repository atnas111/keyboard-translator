import AppKit
import LayoutCore
import Testing
@testable import KeyboardTranslator

/// Use the actual AppKit accessibility methods on an in-process, unattached
/// editor. The simulated keyboard never changes the user's input source.
@MainActor
@Test func nativeEditorSwitchesDuringBothWords() throws {
    let detector = LayoutDetector()
    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
    editor.isRichText = false
    editor.isEditable = true
    editor.isAutomaticTextReplacementEnabled = false
    editor.isAutomaticSpellingCorrectionEnabled = false
    let prefix = "🦊 OK " // Verify the UTF-16 caret after a non-BMP character.
    editor.string = prefix
    editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))

    func cursor() -> TextCursor {
        let selection = editor.accessibilitySelectedTextRange()
        return TextCursor(count: editor.accessibilityNumberOfCharacters(),
                          offset: selection.location, selection: selection.length)
    }

    var layout = TypingLayout.english
    var wordStart = cursor().offset
    var corrected = false
    var switches: [String] = []
    for key in "ghbdtn hello" {
        let before = cursor()
        let input = layout == .english ? String(key) : KeyboardMapping.convert(String(key), from: .english)
        editor.insertText(input, replacementRange: editor.selectedRange())
        let after = cursor()
        #expect(after.edit(since: before) == .insertion(at: before.offset))
        if key.isWhitespace {
            #expect(editor.string == prefix + "привет ")
            wordStart = after.offset
            corrected = false
            continue
        }
        let token = try #require(after.isolatedWord(from: wordStart) { start, length in
            editor.accessibilityString(for: NSRange(location: start, length: length))
        })
        guard !corrected, let change = detector.correction(for: token, layout: layout) else { continue }
        editor.setAccessibilitySelectedTextRange(NSRange(location: wordStart, length: token.utf16.count))
        try #require(editor.accessibilitySelectedText() == token)
        editor.setAccessibilitySelectedText(change.replacement)
        #expect(cursor() == after)
        switches.append(token)
        layout = change.target
        corrected = true
    }

    #expect(switches == ["ghb", "рудд"])
    #expect(layout == .english)
    #expect(editor.string == prefix + "привет hello")
}
