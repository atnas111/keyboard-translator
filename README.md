# Keyboard Translator

**English** · [Русский](README.ru.md)

A macOS menu bar app that corrects Russian and English keyboard layouts as you type. Works offline.

## How it works

Start typing `ghbdtn` with ABC active. On the third key, `ghb` becomes `при` and the keyboard switches to Russian. Keep typing to finish `привет`. It works both ways — `руддщ` becomes `hello`.

Double-tap **Shift** to convert the selection or, if nothing is selected, all text before the cursor.

## Install

1. [Download the ZIP for macOS 14+](https://github.com/atnas111/keyboard-translator/releases/download/v0.3.0/Keyboard-Translator-0.3.0-macOS.zip) (Apple Silicon and Intel). Unzip it, move **Keyboard Translator** to **Applications** and open it.
2. Enable **ABC** and **Russian** under **System Settings → Keyboard → Text Input → Edit**.
3. Click **A·Я → Allow Accessibility…** in the menu bar. Enable **Keyboard Translator** under **Privacy & Security → Accessibility**.

This build is locally signed and hasn’t been notarized by Apple. [If macOS blocks it, see Apple’s guide.](https://support.apple.com/en-us/guide/mac-help/mh40616/mac)
