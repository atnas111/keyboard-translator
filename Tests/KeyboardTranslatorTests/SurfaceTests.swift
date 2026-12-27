import AppKit
import Testing
@testable import KeyboardTranslator

struct SurfaceTests {
    @Test func onlyTheVerifiedForegroundHostMayReceiveWebInput() {
        func allowed(_ active: pid_t?, _ owner: pid_t?, _ original: pid_t?, web: Bool, focus: Bool) -> Bool {
            EditorTransport.canTarget(host: 11, active: active, owner: owner, originalOwner: original,
                                      webContent: web, hostFocusMatches: focus)
        }
        #expect(allowed(11, 11, 11, web: false, focus: true))
        #expect(allowed(11, 22, 22, web: true, focus: true))
        #expect(!allowed(11, 22, 22, web: false, focus: true))
        #expect(!allowed(11, 22, 22, web: true, focus: false))
        #expect(!allowed(11, 23, 22, web: true, focus: true))
        #expect(!allowed(22, 22, 22, web: true, focus: true))
        #expect(!allowed(nil, nil, nil, web: true, focus: true))
    }

    @Test func recognizesRemoteWebKitFieldsWithoutTreatingAllOfSafariAsWebContent() {
        #expect(EditorTransport.isWebKitRenderer("com.apple.WebKit.WebContent"))
        #expect(EditorTransport.isWebKitRenderer("com.apple.WebKit.WebContent.Development"))
        #expect(!EditorTransport.isWebKitRenderer("com.apple.WebKit.WebContentLookalike"))
        #expect(!EditorTransport.isWebKitRenderer("com.apple.Safari"))
        #expect(!EditorTransport.isWebKitRenderer(nil))
    }

    private func point(_ position: Int, in length: Int) -> TextCursor {
        TextCursor(count: length, offset: position, selection: 0)
    }

    @Test func bothOrdersOfDelayedCursorAndCountKeepTheOriginalBaseline() {
        let start = point(2, in: 10)
        #expect(point(3, in: 10).isPartialUpdate(since: start))
        #expect(point(2, in: 11).isPartialUpdate(since: start))
        #expect(!point(3, in: 11).isPartialUpdate(since: start))
        #expect(point(3, in: 11).edit(since: start) == .insertion(at: 2))
        #expect(!point(1, in: 9).isPartialUpdate(since: start))
    }

    @Test func acceptsOnlyShortBurstsSupportedByPhysicalActivity() {
        let first = point(0, in: 0)
        for letters in 2...4 {
            let next = point(letters, in: letters)
            #expect(next.edit(since: first, recentKeyDowns: UInt32(letters)) == .insertion(at: 0))
            #expect(next.edit(since: first, recentKeyDowns: 1) == .reset)
            #expect(next.edit(since: first, recentKeyDowns: 9) == .reset)
        }
        #expect(point(6, in: 6).edit(since: first, recentKeyDowns: 6) == .reset)
        #expect(point(2, in: 3).edit(since: first, recentKeyDowns: 3) == .reset)
        let selection = TextCursor(count: 2, offset: 0, selection: 2)
        #expect(point(3, in: 5).edit(since: selection, recentKeyDowns: 3) == .reset)
    }

    @Test func routesChromiumAndElectronWithoutChangingNativeApplications() {
        for app in ["com.google.Chrome", "com.google.Chrome.beta", "com.microsoft.edgemac",
                    "com.brave.Browser", "company.thebrowser.Browser", "com.openai.codex",
                    "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92"] {
            #expect(EditorTransport.usesChromium(bundleID: app, electron: false))
        }
        #expect(EditorTransport.usesChromium(bundleID: "com.example.chat", electron: true))
        for app in ["com.apple.TextEdit", "com.apple.Safari", "com.apple.Notes", "ru.keepcoder.Telegram",
                    "com.google.chromeless"] {
            #expect(!EditorTransport.usesChromium(bundleID: app, electron: false))
        }
    }

    @Test func acceptsExplicitRichTextboxesButNeverAWholePageOrAnIdentifiedPassword() {
        func allowed(_ role: String, _ web: String?, _ id: String = "") -> Bool {
            LiveCorrectionPolicy.permits(role: role, subrole: nil, protected: false,
                                         identifier: id, webRole: web)
        }
        #expect(allowed(kAXGroupRole, "textbox"))
        #expect(allowed(kAXGroupRole, "searchbox"))
        #expect(!allowed(kAXGroupRole, nil))
        #expect(!allowed("AXWebArea", "textbox"))
        #expect(!allowed(kAXGroupRole, "textbox", "user-password"))
        #expect(!allowed(kAXGroupRole, "textbox", "xterm-helper-textarea"))
    }

    @Test @MainActor func automaticCorrectionTouchesOnlyActivePrefixAndRestoresCaret() async {
        let editor = NSTextView(frame: .init(x: 0, y: 0, width: 420, height: 70))
        editor.isRichText = false
        editor.string = "🙂 ok ghb tail"
        let target = (editor.string as NSString).range(of: "ghb")
        let caret = NSRange(location: NSMaxRange(target), length: 0)
        editor.setSelectedRange(caret)
        var reads: [NSRange] = []
        let access = EditorReplacement.Access(cursor: {
            let sel = editor.selectedRange()
            return TextCursor(count: editor.string.utf16.count, offset: sel.location, selection: sel.length)
        }, read: { span in reads.append(span); return editor.accessibilityString(for: span) },
        select: { span in editor.setAccessibilitySelectedTextRange(span); return true },
        prepare: { text in { editor.setAccessibilitySelectedText(text); return true } })
        let initial = access.cursor()!
        let op = EditorReplacement(using: access, at: initial, range: target, original: "ghb",
                                   replacement: "при", isCurrent: { true })
        let ok = await op.run()
        #expect(ok)
        #expect(editor.string == "🙂 ok при tail")
        #expect(editor.selectedRange() == caret)
        #expect(reads.allSatisfy { $0 == target })
    }
}
