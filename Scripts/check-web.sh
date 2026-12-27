#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:---plain}"
case "$mode" in
    --plain|--multiline|--controlled|--chat) ;;
    *) echo "Usage: $0 [--plain|--multiline|--controlled|--chat]" >&2; exit 2 ;;
esac
service="${KEYBOARD_TRANSLATOR_APP:-$HOME/Applications/Keyboard Translator.app}/Contents/MacOS/KeyboardTranslator"
if [[ ! -x "$service" ]]; then
    echo "Install the menu-bar app first, or set KEYBOARD_TRANSLATOR_APP to its .app path." >&2
    exit 2
fi
status="$("$service" --status)"
if [[ "$status" != "Running · "* ]]; then
    echo "$status" >&2
    exit 2
fi
app="$PWD/.build/WebEditorProbe.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>WebEditorProbe</string>
<key>CFBundleIdentifier</key><string>com.atnas111.WebEditorProbe</string>
<key>CFBundleExecutable</key><string>WebEditorProbe</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
install -m 644 Tools/Integration/BrowserProbe.html "$app/Contents/Resources/"
swiftc -parse-as-library Tools/Integration/WebEditorProbe.swift -o "$app/Contents/MacOS/WebEditorProbe"
report="$(mktemp "${TMPDIR:-/tmp}/keyboard-web.XXXXXXXX")"
trap 'rm -f "$report"' EXIT
# Launch Services brings the disposable test host forward. The host checks
# the active window and DOM focus before every edit and exits on interruption.
open -n -W --stdout "$report" "$app" --args "${mode#--}"
cat "$report"
if grep -q '^SKIP ' "$report"; then exit 2; fi
grep -q '^PASS ' "$report"
