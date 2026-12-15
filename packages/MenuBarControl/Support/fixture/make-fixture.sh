#!/bin/zsh
# make-fixture.sh <out-dir> <AppName> <bundle-id> <title|autosave[|options]>...  : builds and signs a fixture app bundle
# (options, comma-separated: image, hide, remove, grow; see Fixture.swift).
set -euo pipefail
out=$1 name=$2 bundle=$3; shift 3
app="$out/$name.app"
rm -rf "$app"; mkdir -p "$app/Contents/MacOS"
swiftc -O -target arm64-apple-macos27.0 -o "$app/Contents/MacOS/$name" "${0:A:h}/Fixture.swift"
items=""; for spec in "$@"; do items+="<string>$spec</string>"; done
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bundle</string><key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleName</key><string>$name</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string><key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><true/><key>LSMinimumSystemVersion</key><string>27.0</string>
<key>RebrabFixtureItems</key><array>$items</array>
</dict></plist>
PLIST
codesign --force --options runtime --sign "${REBRAB_SIGNING_IDENTITY:-Developer ID Application}" "$app"
echo "$app"
