import AppKit
import Carbon

/// An AX setter may return success before the renderer updates its cache.
/// Keep the editor responsive, observe each transition and submit at most once.
@MainActor
struct EditorReplacement {
    struct Access {
        let cursor: () -> TextCursor?
        let read: (NSRange) -> String?
        let select: (NSRange) -> Bool
        let prepare: (String) -> (() -> Bool)?

        @MainActor
        static func live(_ editor: FocusedText, pid: pid_t, manual: Bool) -> Self {
            Access(cursor: editor.cursor,
                   read: { editor.text(at: $0.location, length: $0.length, limit: manual ? $0.length : 48) },
                   select: { editor.select($0.location, length: $0.length) },
                   prepare: { editor.prepareWrite($0, targetPID: pid, manual: manual) })
        }
    }

    private let access: Access
    private let initial: TextCursor
    private let range: NSRange
    private let original: String
    private let replacement: String
    private let isCurrent: () -> Bool

    init(using access: Access, at initial: TextCursor, range: NSRange,
         original: String, replacement: String, isCurrent: @escaping () -> Bool) {
        self.access = access
        self.initial = initial
        self.range = range
        self.original = original
        self.replacement = replacement
        self.isCurrent = isCurrent
    }

    private var selected: TextCursor {
        TextCursor(count: initial.count, offset: range.location, selection: range.length)
    }

    private var collapsed: TextCursor {
        TextCursor(count: initial.count, offset: NSMaxRange(range), selection: 0)
    }

    private func matches(_ text: String) -> Bool {
        guard let actual = access.read(range) else { return false }
        return actual.utf16.elementsEqual(text.utf16)
    }

    /// Keep a synchronous fast path for AppKit. Wait only for stale or
    /// temporarily missing snapshots. Never post another selection or edit.
    private enum Observation { case ready, waiting, conflict }
    private func waitFor(_ observe: () -> Observation) async -> Bool {
        for delay: UInt64 in [0, 4, 8, 16, 24, 40, 64] {
            if delay > 0 {
                do { try await Task.sleep(nanoseconds: delay * 1_000_000) } catch { return false }
            }
            guard !Task.isCancelled, isCurrent() else { return false }
            switch observe() {
            case .ready: return true
            case .conflict: return false
            case .waiting: continue
            }
        }
        return false
    }

    private func restore(ifMatching expected: String) async -> Bool {
        guard isCurrent(), let current = access.cursor(),
              current == selected || current == collapsed, matches(expected) else { return false }
        if current == initial { return true }
        guard isCurrent(), access.cursor() == current,
              access.select(NSRange(location: initial.offset, length: initial.selection)) else { return false }
        return await waitFor {
            guard let now = access.cursor() else { return .waiting }
            if now == initial { return matches(expected) ? .ready : .conflict }
            return now == current ? .waiting : .conflict
        }
    }

    func run() async -> Bool {
        guard range.location >= 0, range.length > 0, range.length <= initial.count,
              range.location <= initial.count - range.length,
              initial == selected || initial == collapsed,
              original.utf16.count == range.length, replacement.utf16.count == range.length,
              original != replacement, isCurrent(), access.cursor() == initial,
              matches(original), let submit = access.prepare(replacement),
              isCurrent(), access.cursor() == initial else { return false }

        if initial != selected && !access.select(range) { return false }
        var conflicted = false
        let selectionReady = {
            guard let now = access.cursor() else { return Observation.waiting }
            if now == initial && initial != selected { return .waiting }
            guard now == selected else { conflicted = true; return .conflict }
            guard let actual = access.read(range) else { return .waiting }
            guard actual.utf16.elementsEqual(original.utf16) else { conflicted = true; return .conflict }
            return .ready
        }
        guard await waitFor(selectionReady) else {
            // A very delayed renderer may still acknowledge our selection.
            // In this grace period we only collapse it, never insert text.
            if initial != selected, !conflicted, isCurrent(), await waitFor(selectionReady) {
                _ = await restore(ifMatching: original)
            }
            return false
        }

        guard isCurrent(), access.cursor() == selected, matches(original),
              isCurrent(), access.cursor() == selected, submit() else {
            if initial != selected { _ = await restore(ifMatching: original) }
            return false
        }

        let changed = await waitFor {
            guard let now = access.cursor() else { return .waiting }
            guard now == selected || now == collapsed else { return .conflict }
            guard let actual = access.read(range) else { return .waiting }
            if actual.utf16.elementsEqual(replacement.utf16) { return .ready }
            return actual.utf16.elementsEqual(original.utf16) ? .waiting : .conflict
        }
        guard changed else {
            if initial != selected { _ = await restore(ifMatching: original) }
            return false
        }
        return await restore(ifMatching: replacement)
    }
}

/// Chromium and WebKit can advertise writable AXSelectedText without
/// implementing the corresponding operation in their web renderer.
enum EditorTransport {
    static func isWebKitRenderer(_ id: String?) -> Bool {
        guard let id else { return false }
        return id == "com.apple.WebKit.WebContent" || id.hasPrefix("com.apple.WebKit.WebContent.")
    }

    static func canTarget(host: pid_t, active: pid_t?, owner: pid_t?, originalOwner: pid_t?,
                          webContent: Bool, hostFocusMatches: Bool) -> Bool {
        guard host > 0, active == host, let owner, owner > 0, owner == originalOwner,
              hostFocusMatches else { return false }
        return owner == host || webContent
    }

    static func usesChromium(bundleID: String, electron: Bool) -> Bool {
        let id = bundleID.lowercased()
        return electron || ["com.google.chrome", "org.chromium.chromium", "com.microsoft.edgemac",
            "com.brave.browser", "company.thebrowser.browser", "com.vivaldi.vivaldi",
            "com.operasoftware.opera", "com.openai.codex", "com.microsoft.vscode",
            "com.todesktop.230313mzl4w4u92"].contains { id == $0 || id.hasPrefix($0 + ".") }
    }

    static func isChromium(_ app: NSRunningApplication) -> Bool {
        let framework = app.bundleURL?.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
        let electron = framework.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        return usesChromium(bundleID: app.bundleIdentifier ?? "", electron: electron)
    }
}

private extension FocusedText {
    /// Keyboard input goes only to the foreground UI process. The renderer
    /// can own the AX field, but must never become the input destination.
    @MainActor
    func canTargetHost(_ pid: pid_t) -> Bool {
        guard !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        let host = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(host, 0.1)
        guard let focused = Self.focusedElement(in: host) else { return false }
        return EditorTransport.canTarget(host: pid, active: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                         owner: ownerPID, originalOwner: observedOwner, webContent: isWebContent,
                                         hostFocusMatches: CFEqual(focused, element))
    }

    @MainActor
    func prepareWrite(_ text: String, targetPID: pid_t, manual: Bool) -> (() -> Bool)? {
        let direct = Self.canWrite(kAXSelectedTextAttribute, on: element)
        if !useUnicode && direct == true {
            return {
                let result = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString,
                                                          text as CFString)
                return result == .success || result == .cannotComplete
            }
        }
        guard useUnicode || direct == false, canTargetHost(targetPID), CGPreflightPostEventAccess(),
              let (down, up) = Self.unicodeEvents(text, manual: manual) else { return nil }
        return {
            guard canTargetHost(targetPID) else { return false }
            down.postToPid(targetPID)
            up.postToPid(targetPID)
            return true
        }
    }
}
