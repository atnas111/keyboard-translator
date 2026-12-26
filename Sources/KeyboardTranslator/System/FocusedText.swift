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
                        "password", "keychain", "bitwarden", "keepass", "dashlane", "agilebits",
                        "lastpass", "nordpass", "protonpass", "proton.pass", "enpass"]
        return !excluded.contains { lower.contains($0) }
    }

    static func permits(role: String, subrole: String?, protected: Bool, editable: Bool? = nil,
                        identifier: String? = nil) -> Bool {
        guard !protected, editable != false else { return false }
        let description = ((subrole ?? "") + " " + (identifier ?? "")).lowercased()
        guard !["password", "securetextfield", "terminal", "xterm"].contains(where: description.contains)
        else { return false }
        switch role {
        case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, kAXSearchFieldSubrole: return true
        // Some contenteditable widgets expose an editable group. Never treat
        // an arbitrary web page or document as a text editor.
        case kAXGroupRole, "AXWebArea": return editable == true
        default: return false
        }
    }
}

struct FocusedText {
    enum WriteResult { case changed, pending, failed }

    let element: AXUIElement
    private let selectionAttribute: String

    var ownerPID: pid_t? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0 else { return nil }
        return pid
    }

    static func focusedElement(in app: AXUIElement) -> AXUIElement? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &result) == .success,
              let result, CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }

    init?(_ element: AXUIElement) {
        self.element = element
        AXUIElementSetMessagingTimeout(element, 0.1)
        let names = [kAXSelectedTextRangeAttribute, kAXSelectedTextRangesAttribute]
        guard let writable = names.first(where: { Self.canWrite($0, on: element) == true }) else { return nil }
        selectionAttribute = writable
        guard cursor() != nil else { return nil }
    }

    /// Missing setter support and a timeout are different. An ambiguous AX
    /// failure must never cause a second edit through a different mechanism.
    static func canWrite(_ attribute: String, on element: AXUIElement) -> Bool? {
        var writable = DarwinBoolean(false)
        switch AXUIElementIsAttributeSettable(element, attribute as CFString, &writable) {
        case .success: return writable.boolValue
        case .attributeUnsupported: return false
        default: return nil
        }
    }

    private static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, "AXProtectedContent", kAXFocusedAttribute,
        kAXNumberOfCharactersAttribute, kAXSelectedTextRangeAttribute, kAXSelectedTextRangesAttribute,
        "AXEditable", kAXIdentifierAttribute
    ]

    /// Check security, focus and caret in one round trip. Some providers only
    /// implement the individual attribute API. Neither path requests AXValue.
    private func attributes() -> [String: AnyObject]? {
        let keys = Self.attributes
        var result: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &result)
        if status == .success, let values = result as? [AnyObject], values.count == keys.count {
            return Dictionary(uniqueKeysWithValues: zip(keys, values))
        }
        guard status == .notImplemented || status == .attributeUnsupported || status == .illegalArgument
        else { return nil }
        var values: [String: AnyObject] = [:]
        for key in keys {
            var value: CFTypeRef?
            switch AXUIElementCopyAttributeValue(element, key as CFString, &value) {
            case .success: values[key] = value
            case .attributeUnsupported, .noValue: continue
            default: return nil
            }
        }
        return values
    }

    static func decodeRange(_ value: AnyObject?) -> CFRange? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let reference = value as! AXValue
        var span = CFRange()
        guard AXValueGetType(reference) == .cfRange, AXValueGetValue(reference, .cfRange, &span)
        else { return nil }
        return span
    }

    // With an empty AXCopyMultipleAttributeOptions, a failed individual
    // attribute is returned as an AXValue containing an AXError. Unsupported
    // optional flags are normal. A communication error is not permission.
    private static func optionalAttributeAvailable(_ value: AnyObject?) -> Bool {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return true }
        let ax = value as! AXValue
        var error = AXError.failure
        guard AXValueGetType(ax) == .axError, AXValueGetValue(ax, .axError, &error) else { return false }
        return error == .attributeUnsupported || error == .noValue
    }

    static func decodeCursor(_ fields: [String: AnyObject]) -> TextCursor? {
        guard optionalAttributeAvailable(fields[kAXSubroleAttribute]),
              optionalAttributeAvailable(fields["AXProtectedContent"]),
              let role = fields[kAXRoleAttribute] as? String,
              LiveCorrectionPolicy.permits(role: role, subrole: fields[kAXSubroleAttribute] as? String,
                                           protected: fields["AXProtectedContent"] as? Bool == true,
                                           editable: fields["AXEditable"] as? Bool,
                                           identifier: fields[kAXIdentifierAttribute] as? String),
              fields[kAXFocusedAttribute] as? Bool == true,
              let count = fields[kAXNumberOfCharactersAttribute] as? Int else { return nil }
        var range = decodeRange(fields[kAXSelectedTextRangeAttribute])
        if let ranges = fields[kAXSelectedTextRangesAttribute] as? [AnyObject], !ranges.isEmpty {
            guard ranges.count == 1, let single = decodeRange(ranges[0]) else { return nil }
            if let range, range.location != single.location || range.length != single.length { return nil }
            range = single
        }
        guard let span = range, span.location >= 0, span.length >= 0, span.location <= count,
              span.length <= count - span.location else { return nil }
        return TextCursor(count: count, offset: span.location, selection: span.length)
    }

    func cursor() -> TextCursor? {
        guard !IsSecureEventInputEnabled(), let fields = attributes() else { return nil }
        return Self.decodeCursor(fields)
    }

    func isolatedWord(from start: Int, to cursor: TextCursor) -> String? {
        cursor.isolatedWord(from: start) { text(at: $0, length: $1) }
    }

    func text(at location: Int, length: Int, limit: Int = 48) -> String? {
        guard location >= 0, length > 0, length <= limit, !IsSecureEventInputEnabled() else { return nil }
        var range = CFRange(location: location, length: length)
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        for key in [kAXStringForRangeParameterizedAttribute, kAXAttributedStringForRangeParameterizedAttribute] {
            var value: CFTypeRef?
            let status = AXUIElementCopyParameterizedAttributeValue(element, key as CFString, parameter, &value)
            if status == .cannotComplete || status == .invalidUIElement { return nil }
            guard status == .success,
                  let string = value as? String ?? (value as? NSAttributedString)?.string else { continue }
            return string.utf16.count == length ? string : nil
        }
        return nil
    }

    func select(_ location: Int, length: Int) -> Bool {
        var range = CFRange(location: location, length: length)
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        let selection: CFTypeRef = selectionAttribute == kAXSelectedTextRangeAttribute ? value : [value] as CFArray
        return AXUIElementSetAttributeValue(element, selectionAttribute as CFString, selection) == .success
    }

    // Once a write has been attempted, re-read only. An AX timeout can mean
    // the editor accepted the operation but has not reported it back yet.
    func confirmReplacement(_ replacement: String, at before: TextCursor, ifFocused: () -> Bool) -> Bool {
        let length = replacement.utf16.count
        let start = before.offset - length
        let selected = TextCursor(count: before.count, offset: start, selection: length)
        guard ifFocused(), let now = cursor(), now == before || now == selected,
              text(at: start, length: length) == replacement else { return false }
        if now == selected { restoreCaret(ifStillSelecting: replacement, at: before, ifFocused: ifFocused) }
        return ifFocused() && cursor() == before
    }

    func restoreCaret(ifStillSelecting token: String, at before: TextCursor, ifFocused: () -> Bool) {
        let length = token.utf16.count
        let start = before.offset - length
        let selected = TextCursor(count: before.count, offset: start, selection: length)
        guard before.selection == 0, ifFocused(), cursor() == selected,
              text(at: start, length: length) == token, ifFocused(), cursor() == selected else { return }
        _ = select(before.offset, length: 0)
    }

    /// Preflight both paths before touching the selection. Never send delete
    /// keys, use the pasteboard, or retry a text write after an error.
    @MainActor
    func replace(_ original: String, with replacement: String, at before: TextCursor,
                 ifFocused: () -> Bool) -> WriteResult {
        let length = original.utf16.count
        let start = before.offset - length
        guard start >= 0, (1...48).contains(length), length == replacement.utf16.count,
              before.selection == 0, original != replacement, ifFocused(),
              let direct = Self.canWrite(kAXSelectedTextAttribute, on: element) else { return .failed }
        var events: (CGEvent, CGEvent)?
        if !direct {
            guard let pid = ownerPID, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  CGPreflightPostEventAccess(), let input = Self.unicodeEvents(replacement) else { return .failed }
            events = input
        }
        guard cursor() == before, text(at: start, length: length) == original,
              ifFocused(), select(start, length: length) else { return .failed }

        let selected = TextCursor(count: before.count, offset: start, selection: length)
        guard cursor() == selected, text(at: start, length: length) == original,
              ifFocused(), cursor() == selected else {
            restoreCaret(ifStillSelecting: original, at: before, ifFocused: ifFocused)
            return .failed
        }
        if let (down, up) = events {
            guard let pid = ownerPID, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  !IsSecureEventInputEnabled() else {
                restoreCaret(ifStillSelecting: original, at: before, ifFocused: ifFocused)
                return .failed
            }
            down.postToPid(pid)
            up.postToPid(pid)
            return .pending
        }
        let result = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString,
                                                  replacement as CFString)
        if result == .cannotComplete { return .pending }
        guard result == .success else {
            restoreCaret(ifStillSelecting: original, at: before, ifFocused: ifFocused)
            return .failed
        }
        return confirmReplacement(replacement, at: before, ifFocused: ifFocused) ? .changed : .pending
    }

    /// A single Unicode insertion, never multiple chunks. Reject truncation.
    static func unicodeEvents(_ text: String, manual: Bool = false) -> (CGEvent, CGEvent)? {
        let units = Array(text.utf16)
        let forbidden = (manual ? CharacterSet.newlines : .whitespacesAndNewlines).union(.controlCharacters)
        guard (1...(manual ? 256 : 48)).contains(units.count),
              text.rangeOfCharacter(from: forbidden) == nil,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else { return nil }
        for event in [down, up] {
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            var copied = [UniChar](repeating: 0, count: units.count)
            var count = 0
            event.keyboardGetUnicodeString(maxStringLength: copied.count, actualStringLength: &count,
                                           unicodeString: &copied)
            guard count == units.count, copied == units else { return nil }
        }
        return (down, up)
    }
}
