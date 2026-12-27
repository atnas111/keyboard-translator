#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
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
app="$PWD/.build/EditorProbe.app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>EditorProbe</string>
<key>CFBundleIdentifier</key><string>com.atnas111.EditorProbe</string>
<key>CFBundleExecutable</key><string>EditorProbe</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
swiftc -parse-as-library Tools/Integration/EditorProbe.swift -o "$app/Contents/MacOS/EditorProbe"
report="$(mktemp "${TMPDIR:-/tmp}/keyboard-native.XXXXXXXX")"
trap 'rm -f "$report"' EXIT
open -n -W --stdout "$report" "$app" --args "${1:---area}"
cat "$report"
if grep -q '^Skipped' "$report"; then exit 2; fi
grep -q '^PASS ' "$report"
