import AppKit
import Carbon
import LayoutCore

/// Tracks just the focused editor and a bounded run of single-character edits.
/// AX is event driven: text already typed into an unrelated window is ignored.
@MainActor
final class SystemLayoutController {
    static var hasAccessibilityAccess: Bool { AXIsProcessTrusted() }

    static func requestAccessibilityAccess() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    var onStatusChange: ((String) -> Void)?
    private(set) var isRunning = false

    private let detector: LayoutDetector
    private var workspaceObserver: NSObjectProtocol?
    private var layoutObserver: NSObjectProtocol?
    private var observer: AXObserver?
    private var application: AXUIElement?
    private var field: FocusedText?
    private var pendingEdit: DispatchWorkItem?
    private var previous: TextCursor?
    private var run: WordRun?
    private lazy var undoShortcut = UndoShortcut { [weak self] in _ = self?.undoLastCorrection() }

    private struct WordRun {
        enum Phase { case typing, corrected, restored }
        let start: Int
        let layout: TypingLayout
        let fingerprint: Int
        let phase: Phase
    }

    init(detector: LayoutDetector) {
        self.detector = detector
    }

    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }
        guard Self.hasAccessibilityAccess else {
            onStatusChange?("Allow Accessibility access to enable live correction.")
            return false
        }
        guard InputSources.enabled(.english) != nil, InputSources.enabled(.russian) != nil else {
            onStatusChange?("Add ABC and Russian in Keyboard settings.")
            return false
        }
        isRunning = true
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.observeFrontmostApp() }
        }
        let changed = kTISNotifySelectedKeyboardInputSourceChanged as String
        layoutObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(changed), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self, self.run?.layout != InputSources.current { self.clearWord() }
            }
        }
        observeFrontmostApp()
        return true
    }

    func stop() {
        isRunning = false
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
        if let layoutObserver { DistributedNotificationCenter.default().removeObserver(layoutObserver) }
        workspaceObserver = nil
        layoutObserver = nil
        detach()
    }

    private func clearWord() {
        run = nil
        undoShortcut.unregister()
    }

    private func detach() {
        pendingEdit?.cancel()
        pendingEdit = nil
        clearWord()
        previous = nil
        field = nil
        application = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
    }

    private func observeFrontmostApp() {
        detach()
        guard isRunning else { return }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != getpid(), let bundle = app.bundleIdentifier,
              LiveCorrectionPolicy.permits(app: bundle) else {
            onStatusChange?("Paused in this app")
            return
        }
        let pid = app.processIdentifier
        var token: AXObserver?
        let status = AXObserverCreate(pid, { _, element, notification, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                let controller = Unmanaged<SystemLayoutController>.fromOpaque(context).takeUnretainedValue()
                controller.receive(notification as String, from: element)
            }
        }, &token)
        guard status == .success, let token else {
            onStatusChange?("Cannot observe this app")
            return
        }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.1)
        observer = token
        application = appElement
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(token), .commonModes)
        _ = watch(appElement, kAXFocusedUIElementChangedNotification)
        _ = watch(appElement, kAXFocusedWindowChangedNotification)
        focusChanged()
    }

    private func watch(_ element: AXUIElement, _ notification: String) -> Bool {
        guard let observer else { return false }
        let result = AXObserverAddNotification(observer, element, notification as CFString,
                                               Unmanaged.passUnretained(self).toOpaque())
        return result == .success || result == .notificationAlreadyRegistered
    }

    private static let editNotifications = [kAXValueChangedNotification, kAXSelectedTextChangedNotification]

    private func focusChanged() {
        pendingEdit?.cancel()
        pendingEdit = nil
        clearWord()
        previous = nil
        if let field, let observer {
            for name in Self.editNotifications {
                AXObserverRemoveNotification(observer, field.element, name as CFString)
            }
        }
        field = nil
        guard let application, let focused = FocusedText.focusedElement(in: application),
              let editor = FocusedText(focused) else {
            onStatusChange?("Waiting for a supported text field")
            return
        }
        let notifications = Self.editNotifications.map { watch(focused, $0) }
        guard notifications.contains(true) else {
            onStatusChange?("This field does not report edits")
            return
        }
        field = editor
        previous = editor.cursor()
        onStatusChange?("Watching the focused text field")
    }

    private func receive(_ notification: String, from element: AXUIElement) {
        guard isRunning else { return }
        if notification == kAXFocusedUIElementChangedNotification || notification == kAXFocusedWindowChangedNotification {
            focusChanged()
            return
        }
        guard let field, CFEqual(element, field.element), pendingEdit == nil else { return }
        // Read after the current AX callback has returned, when a paired
        // selection/value update has settled. No debounce or space required.
        let job = DispatchWorkItem { [weak self] in
            self?.pendingEdit = nil
            self?.processEdit()
        }
        pendingEdit = job
        DispatchQueue.main.async(execute: job)
    }

    private func processEdit() {
        var pid: pid_t = 0
        guard isRunning, let field, let application,
              AXUIElementGetPid(application, &pid) == .success,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        guard let cursor = field.cursor() else {
            previous = nil
            clearWord()
            return
        }
        let edit = cursor.edit(since: previous)
        previous = cursor
        if edit == .duplicate { return }
        guard case let .insertion(at: offset) = edit, let layout = InputSources.current,
              NSEvent.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            clearWord()
            return
        }
        if run?.layout != layout { clearWord() }
        let start = run?.start ?? offset
        guard let token = field.isolatedWord(from: start, to: cursor),
              KeyboardMapping.layout(of: token) == layout,
              run == nil || run?.fingerprint == String(token.dropLast()).hashValue else {
            clearWord()
            return
        }
        let phase = run?.phase ?? .typing
        run = WordRun(start: start, layout: layout, fingerprint: token.hashValue, phase: phase)
        guard phase == .typing, let correction = detector.correction(for: token, layout: layout) else { return }
        replace(token, with: correction.replacement, target: correction.target, in: field, at: cursor, undo: false)
    }

    /// Convert the entire active word back, including keys typed since the
    /// mid-word fix. No copy of the user's previous text is kept.
    @discardableResult
    func undoLastCorrection() -> Bool {
        guard isRunning, let field, let run, run.phase == .corrected,
              let cursor = field.cursor(), cursor == previous,
              let word = field.isolatedWord(from: run.start, to: cursor), word.hashValue == run.fingerprint,
              InputSources.current == run.layout else {
            clearWord()
            return false
        }
        let original = KeyboardMapping.convert(word, from: run.layout)
        return replace(word, with: original, target: run.layout.opposite, in: field, at: cursor, undo: true)
    }

    @discardableResult
    private func replace(_ token: String, with replacement: String, target: TypingLayout,
                         in editor: FocusedText, at cursor: TextCursor, undo: Bool) -> Bool {
        var pid: pid_t = 0
        guard let application, let run, let source = InputSources.enabled(target),
              AXUIElementGetPid(application, &pid) == .success,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let focused = FocusedText.focusedElement(in: application), CFEqual(focused, editor.element),
              InputSources.current == run.layout,
              editor.replace(token, with: replacement, at: cursor) else {
            clearWord()
            return false
        }
        self.run = WordRun(start: run.start, layout: target, fingerprint: replacement.hashValue,
                           phase: undo ? .restored : .corrected)
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              TISSelectInputSource(source) == noErr else {
            clearWord()
            onStatusChange?("Word corrected, but macOS could not switch layouts")
            return false
        }
        if undo {
            undoShortcut.unregister()
            onStatusChange?("Correction undone")
        } else if undoShortcut.register() {
            onStatusChange?("Switched to " + (target == .english ? "ABC" : "Russian"))
        } else {
            onStatusChange?("Corrected. Control–Option–Z is in use.")
        }
        return true
    }
}
