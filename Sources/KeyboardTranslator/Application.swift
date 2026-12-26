import AppKit
import LayoutCore

/// A menu bar agent. Never activate our own window or take keyboard focus
/// from the editor the user is working in.
@main
@MainActor
final class Application: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let detector = LayoutDetector()
    private lazy var controller = SystemLayoutController(detector: detector)
    private let menu = NSMenu()
    private var item: NSStatusItem!
    private var permissionCheck: Timer?
    private var statusObserver: NSObjectProtocol?
    private var status = "Waiting for a text field"
    private var paused = UserDefaults.standard.bool(forKey: "paused") {
        didSet { UserDefaults.standard.set(paused, forKey: "paused") }
    }

    static func main() {
        if CommandLine.arguments.contains("--status") {
            exit(ServiceStatus.printSnapshot() ? 0 : 1)
        }
        if CommandLine.arguments.contains("--self-check") {
            let detector = LayoutDetector()
            let ok = detector.isReady &&
                detector.correction(for: "ghb", layout: .english)?.replacement == "при" &&
                detector.correction(for: "рудд", layout: .russian)?.replacement == "hell"
            print("Offline dictionaries and prefix checks:", ok ? "OK" : "failed")
            for layout in TypingLayout.allCases {
                print(layout.rawValue, InputSources.enabled(layout) == nil ? "unavailable" : "enabled")
            }
            if !ok { exit(1) }
            return
        }
        let app = NSApplication.shared
        let delegate = Application()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = menu
        menu.delegate = self
        controller.onStatusChange = { [weak self] value in
            self?.status = value
            self?.updateIcon()
        }
        refresh()
        statusObserver = ServiceStatus.serve { [weak self] in
            guard let self else { return "Stopping" }
            return self.controller.isRunning ? "Running · " + self.status : self.status
        }
        // Permission changes don't reliably generate a workspace notification.
        // This timer never reads text. Edits are delivered by AX notifications.
        permissionCheck = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.paused, self.detector.isReady else { return }
                if self.controller.isRunning != SystemLayoutController.hasAccessibilityAccess { self.refresh() }
            }
        }
        permissionCheck?.tolerance = 0.5
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionCheck?.invalidate()
        if let statusObserver { DistributedNotificationCenter.default().removeObserver(statusObserver) }
        controller.stop()
    }

    private func refresh() {
        guard detector.isReady else {
            status = "Language data unavailable"
            updateIcon()
            return
        }
        if paused || !SystemLayoutController.hasAccessibilityAccess {
            controller.stop()
            status = paused ? "Paused" : "Accessibility access needed"
        } else if !controller.isRunning {
            controller.start()
        }
        updateIcon()
    }

    private func updateIcon() {
        let label = "Keyboard Translator · " + status
        guard let button = item?.button else { return }
        button.title = controller.isRunning ? "A⇄Я" : "A·Я"
        button.setAccessibilityLabel(label)
        button.toolTip = label
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
        menu.removeAllItems()
        let title = NSMenuItem(title: "Keyboard Translator", action: nil, keyEquivalent: "")
        title.attributedTitle = NSAttributedString(string: title.title, attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
        menu.addItem(title)
        menu.addItem(withTitle: status, action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        if !SystemLayoutController.hasAccessibilityAccess {
            menu.addItem(withTitle: "Allow Accessibility…", action: #selector(openSettings), keyEquivalent: "").target = self
        }
        let toggle = menu.addItem(withTitle: paused ? "Resume correction" : "Pause correction",
                                  action: #selector(togglePause), keyEquivalent: "")
        toggle.target = self
        if controller.isRunning {
            let shortcut = controller.doubleShiftActive
                ? "⇧ ⇧  Convert selection or text before cursor"
                : "Double Shift unavailable"
            menu.addItem(withTitle: shortcut, action: nil, keyEquivalent: "")
            menu.addItem(withTitle: "Undo current word with ⌃⌥Z", action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Keyboard Translator", action: #selector(quit), keyEquivalent: "q").target = self
    }

    @objc private func togglePause() {
        paused.toggle()
        refresh()
    }

    @objc private func openSettings() {
        paused = false
        SystemLayoutController.requestAccessibilityAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
