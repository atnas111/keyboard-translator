import AppKit
import Carbon

/// AX ranges refer to UTF-16 offsets. Never fetch the whole field's AXValue.
struct TextCursor: Equatable {
    let count: Int
    let offset: Int
    let selection: Int

    enum Edit: Equatable {
        case duplicate
        case insertion(at: Int)
        case reset
    }

    func edit(since previous: TextCursor?) -> Edit {
        guard let old = previous else { return .reset }
        if self == old { return .duplicate }
        // A multi-character paste and several edits batched by the host look
        // identical in AX. Leave both alone instead of rewriting pasted text.
        guard selection == 0, old.selection == 0, count - 1 == old.count, offset - 1 == old.offset
        else { return .reset }
        return .insertion(at: old.offset)
    }

    /// Only read a bounded active word and at most one neighboring UTF-16
    /// unit on either side. An unsupported range is never considered a boundary.
    func isolatedWord(from start: Int, read: (Int, Int) -> String?) -> String? {
        guard start >= 0, selection == 0, (1...48).contains(offset - start),
              start == 0 || read(start - 1, 1)?.first?.isWhitespace == true,
              offset == count || read(offset, 1)?.first?.isWhitespace == true else { return nil }
        return read(start, offset - start)
    }
}

enum LiveCorrectionPolicy {
    static func permits(app bundle: String) -> Bool {
        let lower = bundle.lowercased()
        guard !lower.isEmpty else { return false }
        let excluded = ["terminal", "iterm", "warp-terminal", "ghostty", "alacritty", "kitty", "wezterm",
                        "xcode", "vscode", "vscodium", "sublimetext", "jetbrains", "cursor", "zed-industries",
                        "dev.zed.zed", "com.todesktop.230313mzl4w4u92", "password", "keychain", "bitwarden",
                        "keepass", "dashlane", "agilebits"]
        return !excluded.contains { lower.contains($0) }
    }

    static func permits(role: String, subrole: String?, protected: Bool) -> Bool {
        !protected && (role == kAXTextFieldRole || role == kAXTextAreaRole) &&
            subrole != kAXSecureTextFieldSubrole && subrole != kAXSearchFieldSubrole
    }
}

struct FocusedText {
    let element: AXUIElement

    static func focusedElement(in app: AXUIElement) -> AXUIElement? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &result) == .success,
              let result, CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }

    init?(_ element: AXUIElement) {
        self.element = element
        AXUIElementSetMessagingTimeout(element, 0.1)
        for attribute in [kAXSelectedTextRangeAttribute, kAXSelectedTextAttribute] {
            var writable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(element, attribute as CFString, &writable) == .success,
                  writable.boolValue else { return nil }
        }
        guard cursor() != nil else { return nil }
    }

    /// Check security, focus and cursor in one round trip. Secure fields are
    /// rejected before any request for text, even when the element is reused.
    func cursor() -> TextCursor? {
        guard !IsSecureEventInputEnabled() else { return nil }
        let keys = [kAXRoleAttribute, kAXSubroleAttribute, "AXProtectedContent", kAXFocusedAttribute,
                    kAXNumberOfCharactersAttribute, kAXSelectedTextRangeAttribute]
        var result: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &result) == .success,
              let fields = result as? [AnyObject], fields.count == keys.count,
              let role = fields[0] as? String,
              LiveCorrectionPolicy.permits(role: role, subrole: fields[1] as? String,
                                           protected: fields[2] as? Bool == true),
              fields[3] as? Bool == true, let count = fields[4] as? Int,
              CFGetTypeID(fields[5]) == AXValueGetTypeID() else { return nil }
        let range = fields[5] as! AXValue
        var span = CFRange()
        guard AXValueGetType(range) == .cfRange, AXValueGetValue(range, .cfRange, &span),
              span.location >= 0, span.length >= 0, span.location <= count,
              span.length <= count - span.location else { return nil }
        return TextCursor(count: count, offset: span.location, selection: span.length)
    }

    /// A new run must begin at a word boundary. If the caret is in existing
    /// text, never change the beginning or end of a word under the cursor.
    func isolatedWord(from start: Int, to cursor: TextCursor) -> String? {
        cursor.isolatedWord(from: start, read: text(at:length:))
    }

    private func text(at location: Int, length: Int) -> String? {
        var range = CFRange(location: location, length: length)
        var value: CFTypeRef?
        guard let parameter = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(
                  element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value
              ) == .success, let text = value as? String, text.utf16.count == length else { return nil }
        return text
    }

    private func select(_ location: Int, length: Int) -> Bool {
        var range = CFRange(location: location, length: length)
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    /// Limit writes to an exact, confirmed selection. If selection fails,
    /// never fall back to overwriting the field, typing backspaces or pasting.
    func replace(_ original: String, with replacement: String, at before: TextCursor) -> Bool {
        let length = original.utf16.count
        let start = before.offset - length
        guard start >= 0, length > 0, length == replacement.utf16.count, before.selection == 0,
              cursor() == before, text(at: start, length: length) == original,
              select(start, length: length) else { return false }

        let selected = TextCursor(count: before.count, offset: start, selection: length)
        guard cursor() == selected, text(at: start, length: length) == original,
              AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString,
                                           replacement as CFString) == .success else {
            if cursor() == selected { _ = select(before.offset, length: 0) }
            return false
        }
        // Some editors leave the replacement selected.
        if cursor() == selected { _ = select(before.offset, length: 0) }
        return text(at: start, length: length) == replacement
    }
}
