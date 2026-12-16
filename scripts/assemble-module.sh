#!/bin/zsh
# Wraps a module executable into the .app that ModuleHost launches.
# Usage: assemble-module.sh <executable> <output dir> <parent bundle id> <module id> <name> <version> [signing identity]
set -euo pipefail
exe=$1 out=$2 parent=$3 module=$4 name=$5 version=$6 identity=${7:--}
app="$out/$name.app"
executable=${exe:t}
bundle="$parent.module.$module"
# Thaw answers a module's requests on a scheme named after its bundle ID, so
# a debug and a release copy of the same module never receive each other's replies.
scheme=${bundle:l}
# What the module may ask macOS for, and why. Each permission is requested only when the user adds
# something that needs it, so the strings say what that is.
usage=""
case $module in
    triggers)
        usage="  <key>NSLocationUsageDescription</key><string>Rebrab reads this Mac's location, and the name of the Wi-Fi network, only for triggers you add that depend on them.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>Rebrab reads this Mac's location, and the name of the Wi-Fi network, only for triggers you add that depend on them.</string>
  <key>NSFocusStatusUsageDescription</key><string>Rebrab reads whether a Focus is on, only for triggers you add that depend on it.</string>
  <!-- The module is launched by Rebrab through LaunchServices, so macOS holds it responsible for its own Bluetooth
       use and reads this string from the module's bundle, not from Rebrab's. -->
  <key>NSBluetoothAlwaysUsageDescription</key><string>Rebrab sees which of your paired Bluetooth devices are connected, only for triggers you add that depend on one.</string>"
        ;;
    widgets)
        usage="  <key>NSAppleEventsUsageDescription</key><string>Rebrab Widgets sends Apple events only when you choose a widget action that needs them: Empty the Trash (to Finder) or Switch Light or Dark (to System Events). A program you choose for a widget runs with the same permissions and can send them too.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Rebrab Widgets reaches a device on your own network only when you turn on web requests for widgets and give a widget that device's address.</string>"
        ;;
esac
entitlements="${0:A:h}/module-entitlements/$module.entitlements"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$exe" "$app/Contents/MacOS/$executable"
# The module is an independent process. Its SwiftUI labels resolve in its own main bundle.
case $module in
    automation|triggers|widgets)
        mkdir -p "$app/Contents/Resources"
        catalogs="${0:A:h:h}/targets/Modules/$module"
        xcrun xcstringstool compile "$catalogs/Localizable.xcstrings" \
            --serialization-format binary -o "$app/Contents/Resources"
        if [[ $module == triggers || $module == widgets ]]; then
            xcrun xcstringstool compile "$catalogs/InfoPlist.xcstrings" \
                --serialization-format binary -o "$app/Contents/Resources"
        fi
        ;;
esac
# A module shares the frameworks Xcode puts in Thaw's own Frameworks folder,
# five levels up from its executable, and has no rpath of its own to find them.
hostFrameworks="@executable_path/../../../../../Frameworks"
otool -l "$app/Contents/MacOS/$executable" | grep -q "path $hostFrameworks " ||
    install_name_tool -add_rpath "$hostFrameworks" "$app/Contents/MacOS/$executable"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>$executable</string>
  <key>CFBundleIdentifier</key><string>$bundle</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>${CURRENT_PROJECT_VERSION:-1}</string>
  <key>LSMinimumSystemVersion</key><string>${MACOSX_DEPLOYMENT_TARGET:-27.2}</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>$bundle</string>
      <key>CFBundleURLSchemes</key><array><string>$scheme</string></array>
    </dict>
  </array>
  <key>LSUIElement</key><true/>
  <key>ThawModuleIdentifier</key><string>$module</string>
  <key>ThawModuleMinimumAPIVersion</key><integer>1</integer>
$usage
</dict>
</plist>
PLIST
# Ad-hoc signatures cannot carry a secure timestamp; real ones need one to notarize.
timestamp=--timestamp
[[ $identity == - ]] && timestamp=--timestamp=none
signing=(--force --sign "$identity" --options runtime $timestamp)
[[ -f $entitlements ]] && signing+=(--entitlements "$entitlements")
codesign "${signing[@]}" "$app"
echo "$app"
