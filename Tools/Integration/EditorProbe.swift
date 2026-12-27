import AppKit
import Carbon

// Separate disposable host for the installed menu-bar process. It inserts
// synthetic samples into its OWN text view only, through normal AppKit edits.
// No Accessibility permission, synthetic system key events, or direct calls
// to the detector. macOS must change the real input source for this to pass.
@main
@MainActor
final class EditorProbe: NSObject, NSApplicationDelegate {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 110),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private var editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 440, height: 110))
    private var iteration = 0
    private var switchedAt = [Int]()
    private var firstWord = false
    private var secondWord = false
    private var sourceAtStart = ""
    private let mode = CommandLine.arguments.dropFirst().first ?? "--area"
    private let abc = "com.apple.keylayout.ABC"
    private let ru = "com.apple.keylayout.Russian"
    private var current: String {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return "" }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }

    static func main() {
        let app = NSApplication.shared
        let probe = EditorProbe()
        app.setActivationPolicy(.regular)
        app.delegate = probe
        withExtendedLifetime(probe) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.title = "Keyboard Translator · Integration test"
        let input: NSView
        switch mode {
        case "--field", "--search", "--secure":
            let frame = NSRect(x: 20, y: 38, width: 400, height: 34)
            let field: NSTextField
            if mode == "--secure" { field = NSSecureTextField(frame: frame) }
            else if mode == "--search" { field = NSSearchField(frame: frame) }
            else { field = NSTextField(frame: frame) }
            field.font = .systemFont(ofSize: 21)
            window.contentView?.addSubview(field)
            input = field
        case "--area", "--fast":
            editor.isRichText = false
            editor.font = .systemFont(ofSize: 24)
            editor.textContainerInset = NSSize(width: 20, height: 20)
            window.contentView = editor
            input = editor
        default: finish("Choose --area, --field, --search, --fast or --secure", 2)
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(input)
        NSApp.activate()
        guard let textView = window.firstResponder as? NSTextView else {
            finish("Skipped · no active field editor", 2)
        }
        editor = textView
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        print("Testing", mode)
        DispatchQueue.main.asyncAfter(deadline: .now()+1.0) { self.tick() }
    }

    private func tick() {
        guard NSApp.isActive, window.isKeyWindow, window.firstResponder === editor else {
            finish("Skipped · test window is not active", 2)
        }
        let source = current
        guard source == abc || source == ru else { finish("Skipped · choose ABC or Russian", 2) }
        if iteration == 0 { sourceAtStart = source }
        let fromABC = sourceAtStart == abc
        let latin = Array(fromABC ? "ghbdtn hello" : "hello ghbdtn")
        let cyrillic = Array(fromABC ? "привет руддщ" : "руддщ привет")
        if mode == "--secure" {
            // Only our synthetic fixture. Never emit text from this control.
            let keys = fromABC ? latin : cyrillic
            guard source == sourceAtStart, editor.string == String(keys.prefix(iteration)) else {
                finish("FAIL protected input changed", 1)
            }
            if iteration == keys.count { finish("PASS protected input and source unchanged", 0) }
            editor.insertText(String(keys[iteration]), replacementRange: editor.selectedRange())
            iteration += 1
            DispatchQueue.main.asyncAfter(deadline: .now()+0.12) { self.tick() }
            return
        }
        let expected = fromABC ? "привет hello" : "hello привет"
        let breakAt = fromABC ? 6 : 5
        if iteration > 0 {
            let atExpected = editor.string == String(expected.prefix(iteration))
            let second = iteration > breakAt + 1
            if atExpected && source == (second ? sourceAtStart : (fromABC ? ru : abc)) {
                if !second && switchedAt.isEmpty { switchedAt.append(iteration) }
                if second && switchedAt.count == 1 { switchedAt.append(iteration - breakAt - 1) }
            }
            if iteration == breakAt { firstWord = atExpected && source != sourceAtStart }
            if iteration == latin.count {
                secondWord = atExpected && source == sourceAtStart
                let ok = firstWord && secondWord && switchedAt == (fromABC ? [3,4] : [4,3])
                finish("\(ok ? "PASS" : "FAIL") Start \(fromABC ? "ABC" : "Russian"), first correct \(firstWord), both correct \(secondWord), switch positions \(switchedAt), source restored \(source == sourceAtStart)", ok ? 0 : 1)
            }
        }
        editor.insertText(String((source == abc ? latin : cyrillic)[iteration]), replacementRange: editor.selectedRange())
        iteration += 1
        let interval = mode == "--fast" ? 0.045 : 0.16
        DispatchQueue.main.asyncAfter(deadline: .now() + interval) { self.tick() }
    }

    private func finish(_ summary: String, _ code: Int32) -> Never {
        print(summary)
        exit(code)
    }
}
