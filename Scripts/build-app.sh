#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product KeyboardTranslator
bin="$(swift build -c release --show-bin-path)"
# Stage outside iCloud Drive. It can reattach FinderInfo to bare .app
# directories in Documents even after signing, invalidating a strict check.
stage="$(mktemp -d "${TMPDIR:-/tmp}/keyboard-translator.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/Keyboard Translator.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" dist
install -m 755 "$bin/KeyboardTranslator" "$contents/MacOS/"
install -m 644 Packaging/Info.plist "$contents/Info.plist"
install -m 644 "$bin/KeyboardTranslator_LayoutCore.bundle/"*.lexicon THIRD_PARTY_NOTICES.md "$contents/Resources/"
swift Packaging/Icon.swift "$PWD/.build/KeyboardTranslator.iconset"
iconutil --convert icns .build/KeyboardTranslator.iconset --output "$contents/Resources/KeyboardTranslator.icns"
plutil -lint "$contents/Info.plist"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
"$contents/MacOS/KeyboardTranslator" --self-check
archive="Keyboard Translator.zip"
ditto -c -k --norsrc --keepParent "$app" "$stage/$archive"
mv "$stage/$archive" "dist/$archive"
printf 'Built %s\n' "$PWD/dist/$archive"
