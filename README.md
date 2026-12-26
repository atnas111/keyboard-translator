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

## Privacy and compatibility

The service uses macOS Accessibility notifications for the focused editor. It has no global keystroke listener, network client, clipboard fallback or typing history. It reads a bounded active word and its immediate boundaries, verifies the exact selection before replacing it and keeps a transient fingerprint to detect changes. Pause it in any app where you do not want automatic edits.

- Secure Input, password fields, search fields and common terminals, password managers and code editors are excluded. The app depends on editors correctly exposing protected fields to macOS.
- An editor must report incremental value or selection changes, text ranges and a writable selection. Some web and custom editors do not support this. If edits arrive as a batch, the app leaves them alone because a paste looks the same. Rapid edits can race an Accessibility update.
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

The release test suite reports warm detector latency over 12,000 synthetic decisions. It also exercises AppKit selection replacement using a native text view and a simulated input source. Actual cross-app notification delivery and macOS source changes require the live TextEdit check above.

## How it works

The detector checks both physical-key interpretations on each edit. It considers prefixes of 3–12 characters, preserves plausible prefixes in the current layout and requires stronger evidence for early decisions. The two offline dictionaries cover 87,534 spellings. See the [data build instructions](Tools/LanguageData/README.md) and [attribution and license](THIRD_PARTY_NOTICES.md) for the adapted wordfreq data.
