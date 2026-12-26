import AppKit
import Testing
@testable import KeyboardTranslator

/// These exercise the same checks as the AX callback without accessing any
/// other process, requesting permissions or changing the active input source.
struct LiveCorrectionTests {
    private func cursor(_ count: Int, at caret: Int? = nil, selecting length: Int = 0) -> TextCursor {
        TextCursor(count: count, offset: caret ?? count, selection: length)
    }

    @Test func onlySingleInsertionsAdvanceTheRun() {
        let start = cursor(0)
        #expect(start.edit(since: nil) == .reset)
        #expect(cursor(1).edit(since: start) == .insertion(at: 0))
        #expect(cursor(2).edit(since: cursor(1)) == .insertion(at: 1))
        #expect(cursor(3).edit(since: cursor(2)) == .insertion(at: 2))
        #expect(cursor(3).edit(since: cursor(3)) == .duplicate)
        #expect(cursor(10, at: 4).edit(since: cursor(9, at: 3)) == .insertion(at: 3))
    }

    @Test func batchesPasteBackspaceAndCaretMovesResetTheRun() {
        #expect(cursor(6).edit(since: cursor(0)) == .reset)
        #expect(cursor(4).edit(since: cursor(2)) == .reset)
        #expect(cursor(2).edit(since: cursor(3)) == .reset)
        #expect(cursor(6, at: 4).edit(since: cursor(6)) == .reset)
        #expect(cursor(5, at: 2).edit(since: cursor(4, at: 1, selecting: 1)) == .reset)
        #expect(cursor(5, at: 2, selecting: 1).edit(since: cursor(4, at: 1)) == .reset)
    }

    @Test func onlyReadsTheIsolatedWordAndImmediateBoundaries() {
        let document = "🦊 ghb next" as NSString
        var reads: [NSRange] = []
        let word = cursor(document.length, at: 6).isolatedWord(from: 3) { start, length in
            let range = NSRange(location: start, length: length)
            reads.append(range)
            return document.substring(with: range)
        }
        #expect(word == "ghb")
        #expect(reads == [NSRange(location: 2, length: 1), NSRange(location: 6, length: 1),
                          NSRange(location: 3, length: 3)])
    }

    @Test func avoidsPartialWordsSelectionsAndOversizedReads() {
        let left = cursor(4).isolatedWord(from: 1) { _, _ in "a" }
        let right = cursor(4, at: 3).isolatedWord(from: 0) { _, _ in "x" }
        let missing = cursor(4).isolatedWord(from: 1) { _, _ in nil }
        #expect(left == nil && right == nil && missing == nil)
        var read = false
        for position in [cursor(49), cursor(6, at: 3, selecting: 2), cursor(0)] {
            let word = position.isolatedWord(from: 0) { _, _ in read = true; return "" }
            #expect(word == nil)
        }
        #expect(!read)
    }

    @Test func acceptsEditorsSearchBoxesAndEditableWebControls() {
        #expect(LiveCorrectionPolicy.permits(role: kAXTextAreaRole, subrole: nil, protected: false))
        #expect(LiveCorrectionPolicy.permits(role: kAXTextFieldRole, subrole: nil, protected: false))
        #expect(LiveCorrectionPolicy.permits(role: kAXTextFieldRole, subrole: kAXSearchFieldSubrole, protected: false))
        #expect(LiveCorrectionPolicy.permits(role: kAXComboBoxRole, subrole: nil, protected: false))
        #expect(LiveCorrectionPolicy.permits(role: "AXWebArea", subrole: nil, protected: false, editable: true))
        #expect(LiveCorrectionPolicy.permits(role: kAXGroupRole, subrole: nil, protected: false, editable: true))
    }

    @Test func skipsProtectedStaticAndTerminalFields() {
        #expect(!LiveCorrectionPolicy.permits(role: kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole, protected: false))
        #expect(!LiveCorrectionPolicy.permits(role: kAXTextAreaRole, subrole: nil, protected: false, editable: false))
        #expect(!LiveCorrectionPolicy.permits(role: "AXWebArea", subrole: nil, protected: false))
        #expect(!LiveCorrectionPolicy.permits(role: kAXTextFieldRole, subrole: nil, protected: false,
                                             identifier: "login-password"))
        #expect(!LiveCorrectionPolicy.permits(role: kAXTextAreaRole, subrole: nil, protected: false,
                                             identifier: "xterm-helper-textarea"))
        #expect(!LiveCorrectionPolicy.permits(role: kAXTextAreaRole, subrole: nil, protected: true))
        #expect(!LiveCorrectionPolicy.permits(role: kAXStaticTextRole, subrole: nil, protected: false))
    }

    @Test func permitsEditorsAndBrowsersButSkipsTerminalsAndPasswordManagers() {
        let blocked = ["", "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
                       "com.apple.Passwords", "com.1password.1password", "com.bitwarden.desktop"]
        for bundle in blocked { #expect(!LiveCorrectionPolicy.permits(app: bundle)) }
        let allowed = ["com.apple.TextEdit", "com.apple.Notes", "com.apple.Safari", "com.google.Chrome",
                       "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92"]
        for bundle in allowed { #expect(LiveCorrectionPolicy.permits(app: bundle)) }
    }

    private func range(_ location: Int, _ length: Int = 0) throws -> AXValue {
        var value = CFRange(location: location, length: length)
        return try #require(AXValueCreate(.cfRange, &value))
    }

    @Test func acceptsBothAXRangeEncodingsAndRejectsInconsistentSelections() throws {
        let caret = try range(4)
        let selection = try range(1, 3)
        var fields: [String: AnyObject] = [
            kAXRoleAttribute: kAXTextAreaRole as NSString,
            kAXNumberOfCharactersAttribute: NSNumber(value: 4),
            kAXFocusedAttribute: NSNumber(value: true),
            kAXSelectedTextRangeAttribute: caret
        ]
        #expect(FocusedText.decodeCursor(fields) == cursor(4))
        fields[kAXSelectedTextRangesAttribute] = [caret, selection] as NSArray
        #expect(FocusedText.decodeCursor(fields) == nil)
        fields[kAXSelectedTextRangesAttribute] = [selection] as NSArray
        #expect(FocusedText.decodeCursor(fields) == nil)
        fields[kAXSelectedTextRangeAttribute] = nil
        #expect(FocusedText.decodeCursor(fields) == cursor(4, at: 1, selecting: 3))
        fields[kAXSelectedTextRangesAttribute] = [try range(3, 5)] as NSArray
        #expect(FocusedText.decodeCursor(fields) == nil)
        fields[kAXSelectedTextRangesAttribute] = [caret] as NSArray
        fields["AXProtectedContent"] = NSNumber(value: true)
        #expect(FocusedText.decodeCursor(fields) == nil)
        var timeout = AXError.cannotComplete
        fields["AXProtectedContent"] = AXValueCreate(.axError, &timeout)
        #expect(FocusedText.decodeCursor(fields) == nil)
        var unavailable = AXError.attributeUnsupported
        fields["AXProtectedContent"] = AXValueCreate(.axError, &unavailable)
        #expect(FocusedText.decodeCursor(fields) == cursor(4))
        fields["AXProtectedContent"] = nil
        fields[kAXFocusedAttribute] = NSNumber(value: false)
        #expect(FocusedText.decodeCursor(fields) == nil)
    }

    @Test func unicodeReplacementIsOneUnmodifiedKeyPair() throws {
        // Construct events in memory. Do not post them to a process.
        for token in ["при", "hell", "ПРИВЕТ"] {
            let (down, up) = try #require(FocusedText.unicodeEvents(token))
            #expect(down.type == .keyDown)
            #expect(up.type == .keyUp)
            #expect(down.flags.isEmpty && up.flags.isEmpty)
        }
        #expect(FocusedText.unicodeEvents("") == nil)
        #expect(FocusedText.unicodeEvents("hello\n") == nil)
        #expect(FocusedText.unicodeEvents("\u{7F}") == nil)
        #expect(FocusedText.unicodeEvents(String(repeating: "а", count: 49)) == nil)
    }
}
