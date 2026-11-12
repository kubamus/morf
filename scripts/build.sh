#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Prefer full Xcode when xcode-select still points to Command Line Tools.
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

# Use a local signing identity if present so Finder can load the extension.
# Override with SIGNING_IDENTITY=- for an ad-hoc development build.
identity="${SIGNING_IDENTITY:-}"
if [[ -z "$identity" ]]; then
    identity="$(security find-identity -v -p codesigning | sed -n 's/.*"\(.*\)".*/\1/p' | head -1)"
    identity="${identity:--}"
fi
xcodebuild -project "Open in Ghostty.xcodeproj" -scheme "Open in Ghostty" \
    -configuration Release -derivedDataPath build \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" build
printf '\nBuilt: %s/build/Build/Products/Release/Open in Ghostty.app\n' "$PWD"
if [[ "$identity" == "-" ]]; then
    printf 'Ad-hoc build: Finder may require an Apple Development signature to load the extension.\n'
fi
