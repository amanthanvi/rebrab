#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
# Compile the production observer and extension declarations. The fixture stubs
# dependencies unrelated to naming and runs the same executable in each bundle.
sed -e '/^import MenuBarModel$/d' -e '/^import ThawUI$/d' "$ROOT/Thaw/App/ControlCommandObserver.swift" > "$fixture/Observer.swift"
xcrun swiftc -swift-version 6 -default-isolation MainActor "$fixture/Observer.swift" \
    "$ROOT/targets/ThawControls/ControlCommandNames.swift" "$ROOT/scripts/tests/fixtures/ControlCommandNamesFixture.swift" \
    -o "$fixture/Runner"

names() {
    local id=$1 bundle="$fixture/$1.app"
    mkdir -p "$bundle/Contents/MacOS"
    printf '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string><key>CFBundleExecutable</key><string>Runner</string></dict></plist>\n' \
        "$id" > "$bundle/Contents/Info.plist"
    cp "$fixture/Runner" "$bundle/Contents/MacOS/Runner"
    "$bundle/Contents/MacOS/Runner"
}

for id in com.amanthanvi.rebrab com.amanthanvi.rebrab.dev com.amanthanvi.rebrab-test; do
    app=$(names "$id")
    extension=$(names "$id.ThawControls")
    expected=$(printf '%s.control.toggle-hidden\n%s.control.toggle-zen\n' "$id" "$id")
    if [[ "$app" != "$expected" || "$extension" != "$app" ]]; then
        printf 'Control Center command names disagree for %s\n' "$id" >&2
        exit 1
    fi
done

dispatch_test=$(awk '/func toggleHiddenConfirms[(]/ { print NR; exit }' "$ROOT/ThawTests/App/ControlCommandDispatchTests.swift")
boundary="$ROOT/docs/MENUBAR_CONTROL_BOUNDARY.md"
[[ -n "$dispatch_test" ]] && grep -Fq "ControlCommandDispatchTests.swift#L$dispatch_test)" "$boundary" || {
    echo 'MB-REV-013 does not link to the Control Center dispatch regression' >&2
    exit 1
}
printf 'Control Center command names match for Release, Debug and unsigned builds\n'
