#!/bin/zsh
# Builds rebrabctl-mechanism (release), wraps it in an app bundle and signs it with hardened runtime and the
# bookmark entitlements. Prints the executable path. Run the executable directly (not with `open`) so it
# inherits the terminal's Accessibility permission.
#   REBRAB_SIGNING_IDENTITY  codesign identity (default: the first "Developer ID Application")
set -euo pipefail
cd "${0:A:h}/.."
swift build -c release --product rebrabctl-mechanism >&2
bin="$(swift build -c release --show-bin-path)/rebrabctl-mechanism"
app=.build/rebrabctl-mechanism.app
identity="${REBRAB_SIGNING_IDENTITY:-Developer ID Application}"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp Support/Info.plist "$app/Contents/Info.plist"
cp "$bin" "$app/Contents/MacOS/rebrabctl-mechanism"
codesign --force --options runtime --timestamp --entitlements Support/rebrabctl-mechanism.entitlements \
  --sign "$identity" "$app" >&2
codesign --verify --strict "$app" >&2
echo "$PWD/$app/Contents/MacOS/rebrabctl-mechanism"
