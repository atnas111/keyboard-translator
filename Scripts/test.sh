#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Some standalone Command Line Tools releases ship Swift Testing outside
# SwiftPM's default framework and runtime search paths.
developer="$(xcode-select -p)/Library/Developer"
if [[ -d "$developer/Frameworks/Testing.framework" ]]; then
    swift test --disable-xctest \
        -Xswiftc "-F$developer/Frameworks" \
        -Xlinker -rpath -Xlinker "$developer/Frameworks" \
        -Xlinker -rpath -Xlinker "$developer/usr/lib" "$@"
else
    swift test "$@"
fi
