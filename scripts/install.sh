#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build.sh
destination="${INSTALL_DIR:-$HOME/Applications}"
app="$destination/musfixes.app"
if [[ -e "$app" ]]; then
    printf 'An app already exists at %s. Quit and remove it before reinstalling.\n' "$app" >&2
    exit 1
fi
mkdir -p "$destination"
ditto "build/Build/Products/Release/musfixes.app" "$app"
open "$app"
printf '\nInstalled: %s\nEnable the Finder extension from the app’s settings window.\n' "$app"
