import AppKit
import Carbon
import WebKit

/// A separate WebKit process hosts only the bundled, offline test document.
/// The test never posts keyboard events, requests AX access, selects an input
/// source or calls LayoutCore. Only the installed agent can correct a sample.
@main
@MainActor
final class WebEditorProbe: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 680),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: configuration)
    }()
    private let field = CommandLine.arguments.dropFirst().first ?? "plain"
    private let fixture = Bundle.main.url(forResource: "BrowserProbe", withExtension: "html")
    private var allowInitialLoad = true
    private let abc = "com.apple.keylayout.ABC"
    private let russian = "com.apple.keylayout.Russian"

    static func main() {
        let app = NSApplication.shared
        let delegate = WebEditorProbe()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ["plain", "multiline", "controlled", "chat"].contains(field),
              let fixture else { finish("ERROR invalid field or missing fixture", 1) }
        window.title = "Keyboard Translator · WebKit · " + field
        window.contentView = webView
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(webView)
        NSApp.activate()
        webView.navigationDelegate = self
        webView.loadFileURL(fixture, allowingReadAccessTo: fixture)
        DispatchQueue.main.asyncAfter(deadline: .now() + 18) { self.finish("ERROR test timed out", 1) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard allowInitialLoad, action.targetFrame?.isMainFrame == true,
              let url = action.request.url, url.isFileURL, url == fixture
        else { decisionHandler(.cancel); return }
        allowInitialLoad = false
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task {
            do { try await run() }
            catch { finish("ERROR test script or fixture failed", 1) }
        }
    }

    private func source() -> String {
        guard let input = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(input, kTISPropertyInputSourceID)
        else { finish("SKIP could not identify input source", 2) }
        let id = Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
        guard id == abc || id == russian else { finish("SKIP choose ABC or Russian", 2) }
        return id
    }

    private func page(_ script: String, key: String = "") async throws -> [String: Any] {
        guard NSApp.isActive, window.isKeyWindow, webView.url == fixture
        else { finish("SKIP test window lost focus", 2) }
        let js = """
        const el = document.getElementById(field);
        if (!el || !document.hasFocus()) return {inactive: true};
        """ + script
        let result = try await webView.callAsyncJavaScript(js, arguments: ["field": field, "key": key],
                                                           in: nil, contentWorld: .page)
        guard let data = result as? [String: Any] else { finish("ERROR missing DOM result", 1) }
        if data["inactive"] as? Bool == true { finish("SKIP editor lost focus", 2) }
        return data
    }

    private func run() async throws {
        try await Task.sleep(for: .milliseconds(350))
        _ = try await page("""
        document.getElementById(field + '-reset').click();
        const stats = { selections: 0, externalChanges: 0 };
        el.probeStats = stats;
        const record = () => {
            if (document.activeElement !== el) return;
            const selected = el.isContentEditable
                ? !getSelection().isCollapsed : el.selectionStart !== el.selectionEnd;
            if (selected) stats.selections++;
        };
        document.addEventListener('selectionchange', record);
        el.addEventListener('select', record);
        el.addEventListener('input', () => {
            if (!el.probeInserting) stats.externalChanges++;
        });
        return {inactive: document.activeElement !== el};
        """)
        // WebKit exposes the web process accessibility tree after navigation.
        // Measure the initial attachment separately from typing responses.
        try await Task.sleep(for: .milliseconds(2300))
        let initial = source()
        let fromABC = initial == abc
        let latin = Array(fromABC ? "ghbdtn hello" : "hello ghbdtn")
        let cyrillic = Array(fromABC ? "привет руддщ" : "руддщ привет")
        let expected = fromABC ? "привет hello" : "hello привет"
        let wordBreak = fromABC ? 6 : 5
        var switches: [Int] = []
        var previous = initial
        var firstCorrect = false
        var bothCorrect = false
        var stateSynced = true
        var caretOK = true
        print("WebKit", field, "starting in", fromABC ? "ABC" : "Russian")
        for index in latin.indices {
            let key = String(source() == abc ? latin[index] : cyrillic[index])
            let insert = try await page("""
            if (document.activeElement !== el) return {inactive: true};
            el.probeInserting = true;
            const inserted = document.execCommand('insertText', false, key);
            el.probeInserting = false;
            return {inserted};
            """, key: key)
            guard insert["inserted"] as? Bool == true else { finish("ERROR WebKit rejected insertText", 1) }
            try await Task.sleep(for: .milliseconds(180))
            let result = try await page("""
            if (document.activeElement !== el) return {inactive: true};
            const text = el.isContentEditable ? el.textContent : el.value;
            let start = el.selectionStart, end = el.selectionEnd;
            if (el.isContentEditable) {
              const s = getSelection();
              if (!s.rangeCount || !el.contains(s.anchorNode) || !el.contains(s.focusNode))
                return {inactive: true};
              const range = s.getRangeAt(0), left = document.createRange();
              left.selectNodeContents(el);
              left.setEnd(range.startContainer, range.startOffset);
              start = left.toString().length;
              end = start + range.toString().length;
            }
            if (field === 'controlled') document.getElementById('controlled-redraw').click();
            return {text: text.replaceAll('\\u00a0', ' '), start, end, ...el.probeStats,
                    synced: field !== 'controlled' || el.value === text};
            """)
            let n = index + 1
            let current = source()
            let matches = result["text"] as? String == String(expected.prefix(n))
            let synced = result["synced"] as? Bool == true
            let start = result["start"] as? Int ?? -1, end = result["end"] as? Int ?? -1
            stateSynced = stateSynced && synced
            caretOK = caretOK && start == n && end == n
            if current != previous {
                switches.append(n <= wordBreak ? n : n - wordBreak - 1)
                previous = current
            }
            if n == wordBreak { firstCorrect = matches && current != initial }
            if n == latin.count { bothCorrect = matches && current == initial }
            // Report only positions and assertions, never document text.
            print("key", n, current == abc ? "ABC" : "Russian", "range", start, end,
                  "expected prefix", matches, "state synced", synced,
                  "selections", result["selections"] as? Int ?? -1,
                  "external input events", result["externalChanges"] as? Int ?? -1)
            if start != end { break } // Do not type over a stranded selection.
        }
        let passed = firstCorrect && bothCorrect && stateSynced && caretOK
            && switches == (fromABC ? [3, 4] : [4, 3])
        finish("\(passed ? "PASS" : "FAIL") \(field) switches \(switches), restored \(source() == initial)", passed ? 0 : 1)
    }

    private func finish(_ summary: String, _ code: Int32) -> Never {
        print(summary)
        exit(code)
    }
}
