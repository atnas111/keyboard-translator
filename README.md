# Keyboard Translator

A local macOS menu-bar app that corrects the keyboard layout while you type in another app. It supports the **ABC** and **Russian** input sources. It converts the keys you pressed and changes the active macOS input source so the rest of the word comes out correctly.

| Starting source | Physical keys (ABC labels) | First correction | Finished word |
| --- | --- | --- | --- |
| ABC | `ghbdtn` | `ghb` → `при` | привет |
| Russian | `hello` | `рудд` → `hell` | hello |

The app waits when both languages still make sense, for example `her` and `рук`. Short words of one or two characters stay as typed. Corrections never require Space, Enter or a shortcut.

## Run it

1. Enable ABC and Russian under System Settings → Keyboard → Text Input. The Russian – PC and phonetic layouts use different keys.
2. Open **Keyboard Translator.app** from Applications. Look for **A·Я** in the menu bar. There is no Dock icon or typing window.
3. Choose **Allow Accessibility…** and enable Keyboard Translator under System Settings → Privacy & Security → Accessibility. If needed, use the plus button and choose the installed app. It checks for permission automatically. **A⇄Я** means the service is running. Open its menu to see whether it can edit the focused field.
4. In a new blank TextEdit document, select ABC and physically type `ghbdtn`. Watch the first three characters change, then finish the word. Type a space, then press the physical keys labeled `hello` while Russian is still active. The result should be `привет hello`. Pasting the example bypasses detection.

Use **Control–Option–Z** to undo an automatic switch while the caret is still at the end of that word. This shortcut is only registered while an edit is reversible. **Pause correction** stops observation and is remembered across relaunches. **Quit** stops the process. The app does not add a login item.

## Double Shift

Tap and release Shift twice quickly, using either side. The second press must start within 320 ms of the first release. No other key or click may intervene.

- If you selected text, only that selection changes and it stays selected.
- Otherwise the command converts everything from the start of the field up to the caret, including previous lines. Text after the caret stays intact.
- The command swaps the physical positions in both directions, even for short or ambiguous words. For example, `lf` becomes `да` and `руддщ` becomes `hello`. Repeat the gesture to reverse it. It switches the input source to match the last converted word.
- Punctuation keys that produce Russian letters also swap, such as `,` ↔ `б` and `.` ↔ `ю`. Spaces, newlines, emoji and digits stay intact. Direct text replacement can change rich formatting. Embedded attachments are skipped.

Long or multiline edits require a native writable selection. Editors that accept only the Unicode input fallback must accept the whole change as a single event. This fallback skips control characters, tabs, line breaks, truncated payloads and anything over 256 UTF-16 units. It never uses the clipboard.

## Privacy and compatibility

The service uses macOS Accessibility notifications for the focused editor. A modifier-only listener recognizes double Shift. Aggregate event counters detect interruptions without reading key values. Automatic correction reads a bounded active word and its immediate boundaries. An explicit double Shift reads the requested range. Both paths verify the selection and keep only transient state. There is no network client, clipboard fallback or typing history. Pause it in any app where you do not want automatic edits.

- Ordinary text areas, search fields, web forms, message boxes and code editors are eligible across apps. Secure Input, password fields, common terminals and password managers are excluded. The app depends on editors correctly exposing protected fields to macOS.
- The service checks that the foreground field supports a bounded text read and a writable selection. If the editor cannot write selected text directly, the service can send one Unicode replacement to the same foreground process after verifying the exact selection. It confirms the change before switching layouts. There are no blind deletes or repeated writes.
- In supporting [Electron apps](https://www.electronjs.org/docs/latest/tutorial/accessibility), the service requests the accessibility tree. For editors without notifications, it checks the caret during recent typing. Some custom editors expose too little information for safe edits. Batches that look like pasted text are skipped. Rapid edits can race an Accessibility update.
- Start at the beginning of a field or immediately after whitespace. Pasting, moving the caret, changing the layout manually or editing the middle of a word cancels the current attempt. The service never rewrites an entire document.
- Only one switch is allowed per word. Names, slang and unfamiliar abbreviations can still trigger mistakes. Running multiple layout switchers simultaneously can cause conflicting edits.

## Build and test

Use macOS 14 or newer and a Swift toolchain that includes Swift Testing. Apple Command Line Tools with Swift 6.3.2 were used for this build. No Python or downloaded models are needed for a normal build.

```sh
Scripts/test.sh
Scripts/test.sh -c release
Scripts/build-app.sh
```

The build produces `dist/Keyboard Translator.zip`. Unzip it and move the application to a stable location such as your user Applications folder. This is a locally ad-hoc signed build for development. It has no Developer ID notarization. Replacing it with another build may require removing and re-adding the Accessibility entry. Quit the old version before replacing it.

The release test suite reports warm detector latency over 12,000 synthetic decisions. It also exercises AppKit selection replacement using a native text view and a simulated input source.

## Live verification

With the installed service running, these commands query its status and test both directions across a real process boundary.

```sh
"$HOME/Applications/Keyboard Translator.app/Contents/MacOS/KeyboardTranslator" --status
Scripts/check-live.sh
Scripts/check-live.sh --field
Scripts/check-live.sh --search
```

The status command returns the service state without any typed content. If it reports missing access while System Settings shows an enabled switch, the permission may still refer to the signature of an older build. Remove the stale entry with the minus button and add the installed app again.

Each optional integration check opens a temporary native editor for about four seconds. Leave it focused. The default checks a text area, `--field` a single-line text field and `--search` a search box. The test inserts synthetic letters into its own field using the currently selected layout, checks both actual macOS source changes and the resulting text, then closes. It never uses the clipboard or sends test input to another app. A successful test finishes in the starting layout. Check TextEdit separately using the steps above.

## How it works

The detector checks both physical-key interpretations on each edit. It considers prefixes of 3–12 characters, preserves plausible prefixes in the current layout and requires stronger evidence for early decisions. The two offline dictionaries cover 87,534 spellings. See the [data build instructions](Tools/LanguageData/README.md) and [attribution and license](THIRD_PARTY_NOTICES.md) for the adapted wordfreq data.
