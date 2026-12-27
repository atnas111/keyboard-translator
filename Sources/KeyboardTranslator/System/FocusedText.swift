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

    func edit(since previous: TextCursor?, recentKeyDowns: UInt32 = 0) -> Edit {
        guard let old = previous else { return .reset }
        if self == old { return .duplicate }
        let delta = count - old.count
        // A renderer can combine several keystrokes into one snapshot. Do
        // not treat a paste or an arbitrary value change as a burst of keys.
        guard selection == 0, old.selection == 0, (1...4).contains(delta),
              offset - old.offset == delta, delta == 1 || recentKeyDowns == UInt32(delta)
        else { return .reset }
        return .insertion(at: old.offset)
    }

    func isPartialUpdate(since previous: TextCursor?) -> Bool {
        guard let old = previous, selection == 0, old.selection == 0 else { return false }
        return (count == old.count + 1 && offset == old.offset)
            || (count == old.count && offset == old.offset + 1)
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
                        identifier: String? = nil, webRole: String? = nil) -> Bool {
        guard !protected, editable != false else { return false }
        let description = ((subrole ?? "") + " " + (identifier ?? "")).lowercased()
        guard !["password", "securetextfield", "terminal", "xterm"].contains(where: description.contains)
        else { return false }
        switch role {
        case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, kAXSearchFieldSubrole: return true
        // Some contenteditable widgets expose an editable group. Never treat
        // an arbitrary web page or document as a text editor.
        case kAXGroupRole: return editable == true || webRole == "textbox" || webRole == "searchbox"
        case "AXWebArea": return editable == true
        default: return false
        }
    }
}

struct FocusedText {
    let element: AXUIElement
    private let selectionAttribute: String
    private(set) var useUnicode = false
    private(set) var isWebContent = false
    private(set) var observedOwner: pid_t?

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

    init?(_ element: AXUIElement, useUnicode: Bool = false) {
        self.element = element
        AXUIElementSetMessagingTimeout(element, 0.1)
        let names = [kAXSelectedTextRangeAttribute, kAXSelectedTextRangesAttribute]
        guard let writable = names.first(where: { Self.canWrite($0, on: element) == true }) else { return nil }
        selectionAttribute = writable
        guard cursor() != nil, let owner = ownerPID else { return nil }
        observedOwner = owner
        isWebContent = Self.insideWebArea(element) ||
            EditorTransport.isWebKitRenderer(NSRunningApplication(processIdentifier: owner)?.bundleIdentifier)
        self.useUnicode = useUnicode || isWebContent
    }

    /// Safari and embedded WKWebViews expose remote WebContent elements.
    /// Walk roles only, once per focus change. Never request a page's value.
    private static func insideWebArea(_ element: AXUIElement) -> Bool {
        var node = element
        for _ in 0..<24 {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return false }
            node = value as! AXUIElement
            var role: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &role) == .success,
                  let name = role as? String else { return false }
            if name == "AXWebArea" { return true }
            if name == kAXWindowRole || name == kAXApplicationRole { break }
        }
        return false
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
        "AXEditable", kAXIdentifierAttribute, "AXDOMIdentifier", "AXARIARole"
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
                                           identifier: [fields[kAXIdentifierAttribute], fields["AXDOMIdentifier"]]
                                               .compactMap { $0 as? String }.joined(separator: " "),
                                           webRole: fields["AXARIARole"] as? String),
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
        guard let cursor = Self.decodeCursor(fields) else { return nil }
        // A Chromium contenteditable commonly starts as <p><br></p>. Its
        // placeholder can count as a character even with the caret at zero.
        // Replacing that break with the first letter is a real insertion.
        if useUnicode, cursor.count == 1, cursor.offset == 0, cursor.selection == 0,
           let placeholder = text(at: 0, length: 1), placeholder == "\n" || placeholder == "\u{2028}" {
            return TextCursor(count: 0, offset: 0, selection: 0)
        }
        return cursor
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
        // A timeout may still leave a queued selection in a renderer. The
        // transaction waits for the exact range before it can submit text.
        let result = AXUIElementSetAttributeValue(element, selectionAttribute as CFString, selection)
        return result == .success || result == .cannotComplete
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
