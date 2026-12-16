#!/bin/zsh
# Wraps the ThawExtraHelper executable into one .app per Apple menu extra.
# Usage: assemble-extra-helper.sh <executable> <output dir> <parent bundle id> <role> [signing identity] [compiled localizations]
set -euo pipefail
exe=$1 out=$2 parent=$3 role=$4 identity=${5:--}
case $role in
  focus) name="Rebrab Focus" symbol=moon ;;
  timemachine) name="Rebrab Time Machine" symbol=clock.arrow.trianglehead.counterclockwise.rotate.90 ;;
  timer) name="Rebrab Timer" symbol=timer ;;
  airdrop) name="Rebrab AirDrop" symbol=dot.radiowaves.left.and.right ;;
  nowplaying) name="Rebrab Now Playing" symbol=play.circle ;;
  user) name="Rebrab User Switcher" symbol=person.crop.circle ;;
  textinput) name="Rebrab Text Input" symbol=keyboard ;;
  space) name="Rebrab Space" symbol=square.stack ;;
  slot[1-6]) name="Rebrab Stand-In ${role#slot}" symbol=square.dashed ;;
  *) echo "unknown role $role" >&2; exit 1 ;;
esac
app="$out/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$exe" "$app/Contents/MacOS/ThawExtraHelper"
if [[ -n ${6:-} ]]; then
    ditto "$6" "$app/Contents/Resources"
else
    mkdir -p "$app/Contents/Resources"
    xcrun xcstringstool compile "${0:A:h:h}/targets/Modules/extras/Localizable.xcstrings" \
        --serialization-format binary -o "$app/Contents/Resources"
fi
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>ThawExtraHelper</string>
  <key>CFBundleIdentifier</key><string>$parent.extra.$role</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${MARKETING_VERSION:-1.2.0}</string>
  <key>CFBundleVersion</key><string>${CURRENT_PROJECT_VERSION:-6}</string>
  <key>LSMinimumSystemVersion</key><string>${MACOSX_DEPLOYMENT_TARGET:-27.2}</string>
  <key>LSUIElement</key><true/>
  <key>ThawExtraSymbol</key><string>$symbol</string>
</dict>
</plist>
PLIST
# Ad-hoc signatures cannot carry a secure timestamp; real ones need one to notarize.
timestamp=--timestamp
[[ $identity == - ]] && timestamp=--timestamp=none
codesign --force --sign "$identity" --options runtime $timestamp "$app"
echo "$app"
