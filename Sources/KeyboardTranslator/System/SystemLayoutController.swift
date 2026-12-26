import AppKit
import Carbon
import LayoutCore

/// Watch the focused editor only. Never subscribe to the global keystroke stream.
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
    private var appObserver: AXObserver?
    private var helperObserver: AXObserver?
    private var application: AXUIElement?
    private var frontPID: pid_t?
    private var field: FocusedText?
    private var pendingEdit: DispatchWorkItem?
    private var pendingWrite: DispatchWorkItem?
    private var focusCheck: Timer?
    private var editCheck: Timer?
    private var lastCheckedKeyCount: UInt32 = 0
    private var previous: TextCursor?
    private var run: WordRun?
    private var manualEdit: UUID?
    private lazy var doubleShift = DoubleShift { [weak self] in self?.swapSelectionOrPrefix() }
    private(set) var doubleShiftActive = false
    private lazy var undoShortcut = UndoShortcut { [weak self] in _ = self?.undoLastCorrection() }

    private struct WordRun {
        enum Phase { case typing, corrected, restored }
        let start: Int
        let layout: TypingLayout
        let fingerprint: Int
        let phase: Phase
    }

    init(detector: LayoutDetector) { self.detector = detector }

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
        doubleShiftActive = doubleShift.start()
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let activated = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.attach(to: activated ?? NSWorkspace.shared.frontmostApplication) }
        }
        let changed = kTISNotifySelectedKeyboardInputSourceChanged as String
        layoutObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(changed), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self, self.run?.layout != InputSources.current { self.clearWord() }
            }
        }
        attach(to: NSWorkspace.shared.frontmostApplication)
        // Browsers sometimes expose a new editor after activation, or replace
        // their renderer without a corresponding AX focus notification.
        focusCheck = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcileFocus() }
        }
        focusCheck?.tolerance = 0.1
        return true
    }

    func stop() {
        isRunning = false
        doubleShift.stop()
        doubleShiftActive = false
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
        if let layoutObserver { DistributedNotificationCenter.default().removeObserver(layoutObserver) }
        workspaceObserver = nil
        layoutObserver = nil
        focusCheck?.invalidate()
        focusCheck = nil
        detach()
    }

    private func clearWord() {
        pendingWrite?.cancel()
        pendingWrite = nil
        run = nil
        undoShortcut.unregister()
    }

    private func clearField() {
        manualEdit = nil
        editCheck?.invalidate()
        editCheck = nil
        pendingEdit?.cancel()
        pendingEdit = nil
        clearWord()
        previous = nil
        if let field, let observer = helperObserver ?? appObserver {
            for name in Self.editNotifications {
                AXObserverRemoveNotification(observer, field.element, name as CFString)
            }
        }
        if let helperObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(helperObserver), .commonModes)
        }
        helperObserver = nil
        field = nil
    }

    private func detach() {
        clearField()
        application = nil
        frontPID = nil
        if let appObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(appObserver), .commonModes)
        }
        appObserver = nil
    }

    private func makeObserver(_ pid: pid_t) -> AXObserver? {
        var token: AXObserver?
        let status = AXObserverCreate(pid, { _, element, notification, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                let controller = Unmanaged<SystemLayoutController>.fromOpaque(context).takeUnretainedValue()
                controller.receive(notification as String, from: element)
            }
        }, &token)
        guard status == .success, let token else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(token), .commonModes)
        return token
    }

    private func attach(to app: NSRunningApplication?) {
        detach()
        guard isRunning, let app else { return }
        let pid = app.processIdentifier
        frontPID = pid
        guard pid != getpid(), let bundle = app.bundleIdentifier,
              LiveCorrectionPolicy.permits(app: bundle) else {
            onStatusChange?("Paused in this app")
            return
        }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.1)
        application = appElement
        // Electron supports this opt-in to publish the editable AX tree.
        // Set it only on hosts that advertise the writable attribute.
        let manual = "AXManualAccessibility" as CFString
        var writable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(appElement, manual, &writable) == .success, writable.boolValue {
            AXUIElementSetAttributeValue(appElement, manual, kCFBooleanTrue)
        }
        appObserver = makeObserver(pid)
        _ = watch(appObserver, appElement, kAXFocusedUIElementChangedNotification)
        _ = watch(appObserver, appElement, kAXFocusedWindowChangedNotification)
        focusChanged()
    }

    private func reconcileFocus() {
        guard isRunning else { return }
        let active = NSWorkspace.shared.frontmostApplication
        if active?.processIdentifier != frontPID {
            attach(to: active)
        } else if application != nil {
            focusChanged()
        }
    }

    private func watch(_ observer: AXObserver?, _ element: AXUIElement, _ notification: String) -> Bool {
        guard let observer else { return false }
        let result = AXObserverAddNotification(observer, element, notification as CFString,
                                               Unmanaged.passUnretained(self).toOpaque())
        return result == .success || result == .notificationAlreadyRegistered
    }

    private static let editNotifications = [kAXValueChangedNotification, kAXSelectedTextChangedNotification]

    private func focusChanged() {
        guard let application else { return }
        let focused = FocusedText.focusedElement(in: application)
        if let field, let focused, CFEqual(field.element, focused) { return }
        clearField()
        guard let focused, let editor = FocusedText(focused), let pid = editor.ownerPID else {
            onStatusChange?("Waiting for a supported text field")
            return
        }
        if pid != frontPID { helperObserver = makeObserver(pid) }
        let observer = pid == frontPID ? appObserver : helperObserver
        for name in Self.editNotifications { _ = watch(observer, focused, name) }
        field = editor
        previous = editor.cursor()
        // Some hosts accept observer registration but skip notifications.
        // Reconcile once after a new key if the editor hasn't notified us.
        // The aggregate counter gives no information about which key was typed.
        lastCheckedKeyCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        editCheck = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let count = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
                guard count != self.lastCheckedKeyCount else { return }
                let elapsed = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
                guard elapsed >= 0.008 else { return }
                self.lastCheckedKeyCount = count
                self.processEdit()
            }
        }
        onStatusChange?("Ready in the focused text field")
    }

    private func receive(_ notification: String, from element: AXUIElement) {
        guard isRunning else { return }
        if notification == kAXFocusedUIElementChangedNotification || notification == kAXFocusedWindowChangedNotification {
            focusChanged()
            return
        }
        // Some apps post the notification on the parent instead of the field.
        // The notification is just a signal; we still read only the verified editor.
        guard field != nil, pendingEdit == nil,
              pendingWrite == nil, manualEdit == nil else { return }
        let job = DispatchWorkItem { [weak self] in
            self?.pendingEdit = nil
            self?.processEdit()
        }
        pendingEdit = job
        DispatchQueue.main.async(execute: job)
    }

    private func processEdit() {
        guard isRunning, let field, pendingWrite == nil, manualEdit == nil, let frontPID,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == frontPID else { return }
        guard let cursor = field.cursor() else {
            clearField()
            return
        }
        let edit = cursor.edit(since: previous)
        previous = cursor
        if edit == .duplicate { return }
        lastCheckedKeyCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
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

    /// Only a deliberate double tap can extend a read beyond the active word.
    /// Discard delayed results if the editor or input source has since changed.
    private func swapSelectionOrPrefix() {
        guard isRunning, manualEdit == nil, pendingWrite == nil, !IsSecureEventInputEnabled() else { return }
        reconcileFocus()
        guard let editor = field, let pid = frontPID, let layout = InputSources.current,
              isCurrent(editor, layout) else { return }
        pendingEdit?.cancel()
        pendingEdit = nil
        clearWord()
        let token = UUID()
        manualEdit = token
        ManualCorrection.perform(in: editor, targetPID: pid, stillFocused: { [weak self] in
            guard let self, self.manualEdit == token else { return false }
            return self.isCurrent(editor, layout)
        }) { [weak self] target in
            guard let self, self.manualEdit == token else { return }
            self.manualEdit = nil
            self.previous = nil
            guard self.isCurrent(editor, layout) else { return }
            self.previous = editor.cursor()
            guard let target else {
                self.onStatusChange?("No convertible text or unsupported selection")
                return
            }
            if target != layout {
                guard let source = InputSources.enabled(target), TISSelectInputSource(source) == noErr else {
                    self.onStatusChange?("Text converted, but macOS could not switch layouts")
                    return
                }
            }
            self.onStatusChange?("Double Shift · " + (target == .english ? "ABC" : "Russian"))
        }
    }

    @discardableResult
    func undoLastCorrection() -> Bool {
        guard isRunning, pendingWrite == nil, let field, let run, run.phase == .corrected,
              let cursor = field.cursor(), cursor == previous,
              let word = field.isolatedWord(from: run.start, to: cursor), word.hashValue == run.fingerprint,
              InputSources.current == run.layout else { return false }
        return replace(word, with: KeyboardMapping.convert(word, from: run.layout),
                       target: run.layout.opposite, in: field, at: cursor, undo: true)
    }

    private func isCurrent(_ editor: FocusedText, _ originalLayout: TypingLayout) -> Bool {
        guard isRunning, let frontPID, let application,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == frontPID,
              let focused = FocusedText.focusedElement(in: application), CFEqual(focused, editor.element)
        else { return false }
        return InputSources.current == originalLayout
    }

    @discardableResult
    private func replace(_ token: String, with replacement: String, target: TypingLayout,
                         in editor: FocusedText, at cursor: TextCursor, undo: Bool) -> Bool {
        guard let run, let source = InputSources.enabled(target), isCurrent(editor, run.layout) else {
            clearWord()
            return false
        }
        let stillFocused = { [weak self] in self?.isCurrent(editor, run.layout) == true }
        let finish = { [weak self] in
            self?.finishSwitch(to: target, source: source, original: run, replacement: replacement,
                               undo: undo, in: editor) == true
        }
        switch editor.replace(token, with: replacement, at: cursor, ifFocused: stillFocused) {
        case .changed:
            return finish()
        case .failed:
            clearWord()
            onStatusChange?("This field declined the edit")
            return false
        case .pending:
            // A renderer or Unicode input event can finish asynchronously.
            // Confirm the exact change before switching. Never repeat a write.
            confirm(after: [10, 20, 40], check: {
                editor.confirmReplacement(replacement, at: cursor, ifFocused: stillFocused)
            }, success: { _ = finish() }, timeout: { [weak self] in
                editor.restoreCaret(ifStillSelecting: token, at: cursor, ifFocused: stillFocused)
                self?.clearWord()
                self?.previous = nil
                self?.onStatusChange?("Could not confirm the edit")
            })
            return true
        }
    }

    private func confirm(after delays: ArraySlice<Int>, check: @escaping () -> Bool,
                         success: @escaping () -> Void, timeout: @escaping () -> Void) {
        guard let delay = delays.first else { timeout(); return }
        let job = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingWrite = nil
            if check() {
                success()
            } else {
                self.confirm(after: delays.dropFirst(), check: check, success: success, timeout: timeout)
            }
        }
        pendingWrite = job
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: job)
    }

    private func finishSwitch(to target: TypingLayout, source: TISInputSource, original: WordRun,
                              replacement: String, undo: Bool, in editor: FocusedText) -> Bool {
        guard isCurrent(editor, original.layout) else { clearWord(); return false }
        run = WordRun(start: original.start, layout: target, fingerprint: replacement.hashValue,
                      phase: undo ? .restored : .corrected)
        guard TISSelectInputSource(source) == noErr else {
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
