#!/usr/bin/env bash
# Checks scripts/string-catalog.py's check and check-build against a small fake checkout.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
TEMP_DIR=$(mktemp -d)
trap 'rm -rf "$TEMP_DIR"' EXIT
mkdir -p "$TEMP_DIR/scripts" "$TEMP_DIR/Thaw/Resources"
cp "$ROOT/scripts/string-catalog.py" "$TEMP_DIR/scripts/"

catalog() {
    printf '{"sourceLanguage":"en","strings":{%s},"version":"1.1"}' "$1" > "$TEMP_DIR/Thaw/Resources/Localizable.xcstrings"
}

expect() {
    local expected_status=$1 actual_status=0
    python3 "$TEMP_DIR/scripts/string-catalog.py" check > "$TEMP_DIR/output" 2>&1 || actual_status=$?
    if [[ "$actual_status" != "$expected_status" ]]; then
        printf 'Expected exit %s, got %s\n' "$expected_status" "$actual_status" >&2
        cat "$TEMP_DIR/output" >&2
        exit 1
    fi
}

cat > "$TEMP_DIR/Thaw/A.swift" <<'SWIFT'
import SwiftUI
struct A: View {
    let count: Int
    let name: String
    var body: some View {
        Text("Plain")
        Text("\(count) items in \(name)")
        Button(String(localized: "Done")) {}
        Text(verbatim: "Not localized")
    }
}
SWIFT

# Every literal has a key; an interpolation matches whatever specifier the compiler gave it.
catalog '"Plain":{},"%lld items in %@":{},"Done":{}'
expect 0

# A missing plain key is named with its file and line.
catalog '"%lld items in %@":{},"Done":{}'
expect 1
grep -q 'Thaw/A.swift:6: "Plain" is not in Localizable.xcstrings' "$TEMP_DIR/output"
grep -q '1 literal(s) missing' "$TEMP_DIR/output"

# An interpolated key needs the same text around its specifiers.
catalog '"Plain":{},"%lld items for %@":{},"Done":{}'
expect 1
grep -q 'Thaw/A.swift:7: "%arg items in %arg"' "$TEMP_DIR/output"

# A specifier doesn't match across words: "%@" alone is not "%arg items in %arg".
catalog '"Plain":{},"%@":{},"Done":{}'
expect 1

# Text(verbatim:) isn't a key.
if grep -q 'Not localized' "$TEMP_DIR/output"; then
    echo 'Text(verbatim:) was reported' >&2
    exit 1
fi

# check-build reads the compiler's .stringsdata from a derived data folder, so it sees the keys `check` can't.
DERIVED="$TEMP_DIR/derived"
OBJECTS="$DERIVED/Build/Intermediates.noindex/Thaw.build/Debug"
mkdir -p "$OBJECTS/Thaw.build/Objects-normal/arm64" "$OBJECTS/ThawControls.build/Objects-normal/arm64"
mkdir -p "$TEMP_DIR/targets/ThawControls"

# stringsdata <target> <source> <table> <line> <key>... writes a .stringsdata the way the compiler does.
stringsdata() {
    local target=$1 source=$2 table=$3 line=$4
    shift 4
    python3 - "$OBJECTS/$target.build/Objects-normal/arm64/$(basename "$source" .swift).stringsdata" \
        "$source" "$table" "$line" "$@" <<'PY'
import json, sys
path, source, table, line, *keys = sys.argv[1:]
entries = [{"comment": "", "key": key, "location": {"startingColumn": 1, "startingLine": int(line)}} for key in keys]
with open(path, "w") as file:
    json.dump({"source": source, "tables": {table: entries}, "version": 1}, file)
PY
}

expect_build() {
    local expected_status=$1 actual_status=0
    shift
    python3 "$TEMP_DIR/scripts/string-catalog.py" check-build "$DERIVED" "$@" > "$TEMP_DIR/output" 2>&1 || actual_status=$?
    if [[ "$actual_status" != "$expected_status" ]]; then
        printf 'Expected check-build exit %s, got %s\n' "$expected_status" "$actual_status" >&2
        cat "$TEMP_DIR/output" >&2
        exit 1
    fi
}

cat > "$TEMP_DIR/targets/ThawControls/W.swift" <<'SWIFT'
import SwiftUI
struct W { let title: LocalizedStringResource = "Toggle" }
SWIFT

# Every key the compiler names is in its catalog; ThawControls has no catalog yet, so it is skipped and says why.
catalog '"Plain":{},"%lld items in %@":{},"Done":{},"Typed title":{}'
stringsdata Thaw "$TEMP_DIR/Thaw/A.swift" Localizable 6 "Plain" "%lld items in %@" "Done" "Typed title"
expect_build 0
grep -q 'ThawControls skipped: it has no catalog yet (#365)' "$TEMP_DIR/output"
grep -q 'all 4 keys' "$TEMP_DIR/output"

# A key only the compiler can see (a LocalizedStringResource's value, an own function's parameter) is named with
# its file and line.
catalog '"Plain":{},"%lld items in %@":{},"Done":{}'
expect_build 1
grep -q 'Thaw/A.swift:6: "Typed title" is not in the Thaw catalog' "$TEMP_DIR/output"
grep -q '1 key(s) the compiler names are missing' "$TEMP_DIR/output"

# The compiler's key carries its real specifiers: %lld is not %@.
catalog '"Plain":{},"%@ items in %@":{},"Done":{},"Typed title":{}'
expect_build 1
grep -q '"%lld items in %@" is not in the Thaw catalog' "$TEMP_DIR/output"

# ThawControls is checked against its own catalog once it has one, not against the app's.
catalog '"Plain":{},"%lld items in %@":{},"Done":{},"Typed title":{},"Toggle":{}'
printf '{"sourceLanguage":"en","strings":{"Other":{}},"version":"1.1"}' > "$TEMP_DIR/targets/ThawControls/Localizable.xcstrings"
stringsdata ThawControls "$TEMP_DIR/targets/ThawControls/W.swift" Localizable 2 "Toggle"
expect_build 1
grep -q 'targets/ThawControls/W.swift:2: "Toggle" is not in the ThawControls catalog' "$TEMP_DIR/output"
printf '{"sourceLanguage":"en","strings":{"Toggle":{}},"version":"1.1"}' > "$TEMP_DIR/targets/ThawControls/Localizable.xcstrings"
expect_build 0

# A table with no catalog (the App Shortcuts phrases) is a note, not a failure.
stringsdata ThawControls "$TEMP_DIR/targets/ThawControls/W.swift" AppShortcuts 2 "Phrase"
expect_build 0
grep -q 'ThawControls: 1 entry in the table AppShortcuts, which has no catalog here; not checked' "$TEMP_DIR/output"
stringsdata ThawControls "$TEMP_DIR/targets/ThawControls/W.swift" Localizable 2 "Toggle"

# A .stringsdata another checkout's sources made in a shared derived data folder doesn't count.
stringsdata Thaw "/elsewhere/Thaw/B.swift" Localizable 1 "Not ours"
expect_build 0

# A build started through a directory alias can use that spelling even when
# Python sees the physical checkout. macOS has this alias for /var and /tmp.
ln -s "$TEMP_DIR" "$TEMP_DIR/checkout-alias"
stringsdata Thaw "$TEMP_DIR/checkout-alias/Thaw/A.swift" Localizable 6 "Plain" "%lld items in %@" "Done" "Typed title"
expect_build 0
grep -q 'all 5 keys' "$TEMP_DIR/output"

# The other direction matters when the build ran from the physical path.
stringsdata Thaw "$TEMP_DIR/Thaw/A.swift" Localizable 6 "Plain" "%lld items in %@" "Done" "Typed title"
python3 "$TEMP_DIR/checkout-alias/scripts/string-catalog.py" check-build "$DERIVED" > "$TEMP_DIR/output" 2>&1
grep -q 'all 5 keys' "$TEMP_DIR/output"

# A different physical checkout with the same relative filenames is still foreign.
mkdir -p "$TEMP_DIR/other/Thaw"
cp "$TEMP_DIR/Thaw/A.swift" "$TEMP_DIR/other/Thaw/A.swift"
stringsdata Thaw "$TEMP_DIR/other/Thaw/A.swift" Localizable 6 "Plain"
expect_build 1
grep -q '1 Thaw source(s) have no up-to-date .stringsdata' "$TEMP_DIR/output"
stringsdata Thaw "$TEMP_DIR/Thaw/A.swift" Localizable 6 "Plain" "%lld items in %@" "Done" "Typed title"

# A source edited after its build has no up-to-date .stringsdata, which stops the check instead of passing.
sleep 1
touch "$TEMP_DIR/Thaw/A.swift"
expect_build 1
grep -q '1 Thaw source(s) have no up-to-date .stringsdata' "$TEMP_DIR/output"
grep -q 'Thaw/A.swift' "$TEMP_DIR/output"

# The compiler doesn't rewrite a .stringsdata whose content is unchanged, so after an edit that changes no string it
# stays older than the source while the same compile's .o is new. stamp <seconds> <file>... sets their times.
stamp() {
    local when=$1
    shift
    python3 -c 'import os, sys; [os.utime(f, (int(sys.argv[1]),) * 2) for f in sys.argv[2:]]' "$when" "$@"
}
ARM64="$OBJECTS/Thaw.build/Objects-normal/arm64"
touch "$ARM64/A.o"

# Stale .stringsdata, newer .o: the compile ran after the edit, so the source counts as built.
stamp 2000000000 "$TEMP_DIR/Thaw/A.swift"
stamp 1900000000 "$ARM64/A.stringsdata"
stamp 2100000000 "$ARM64/A.o"
expect_build 0

# A different configuration can have a newer .stringsdata but still be stale.
RELEASE="$DERIVED/Build/Intermediates.noindex/Thaw.build/Release"
mkdir -p "$RELEASE/Thaw.build/Objects-normal/arm64"
OBJECTS="$RELEASE" stringsdata Thaw "$TEMP_DIR/Thaw/A.swift" Localizable 7 "Release only"
RELEASE_FILE="$RELEASE/Thaw.build/Objects-normal/arm64/A.stringsdata"
stamp 1950000000 "$RELEASE_FILE"
expect_build 0

# Both fresh configurations count, including a key in the older of the two compilations.
stamp 2050000000 "$RELEASE_FILE"
expect_build 1
grep -q 'Release only' "$TEMP_DIR/output"
stamp 2150000000 "$RELEASE_FILE"
catalog '"Release only":{}'
expect_build 1
grep -q 'Typed title' "$TEMP_DIR/output"
catalog '"Plain":{},"%lld items in %@":{},"Done":{},"Typed title":{}'
rm "$RELEASE_FILE"

# Stale .stringsdata, older .o: no compile since the edit, so it still stops.
stamp 1950000000 "$ARM64/A.o"
expect_build 1
grep -q '1 Thaw source(s) have no up-to-date .stringsdata' "$TEMP_DIR/output"

# A fresh .stringsdata passes with no .o beside it.
rm "$ARM64/A.o"
stamp 2100000000 "$ARM64/A.stringsdata"
expect_build 0

# No .stringsdata at all stops, however new the .o.
rm "$ARM64/A.stringsdata"
touch "$ARM64/A.o"
expect_build 1
grep -q 'Thaw/A.swift' "$TEMP_DIR/output"

# App packages look up strings in Rebrab. Separate executables look them up in their own bundle.
stamp 2000000000 "$TEMP_DIR/Thaw/A.swift"
stringsdata Thaw "$TEMP_DIR/Thaw/A.swift" Localizable 6 "Plain" "%lld items in %@" "Done" "Typed title"
stamp 2100000000 "$ARM64/A.stringsdata"
package_fixture() {
    local package=$1 target=$2 key=$3
    local source="$TEMP_DIR/packages/$package/Sources/$target/Feature.swift"
    mkdir -p "$(dirname "$source")" "$OBJECTS/$target.build/Objects-normal/arm64"
    printf 'let title = String(localized: "%s")\n' "$key" > "$source"
    stringsdata "$target" "$source" Localizable 1 "$key"
}

package_fixture NotchClipboard NotchClipboard "History"
package_fixture ThawWidgets WidgetsUI "Add widget"
package_fixture ThawTriggers TriggersCore "Check rule"
package_fixture ThawAutomation Automation "Automation"
package_fixture ThawExtras ExtraRunner "Extra"
package_fixture MenuBarControl rebrabctl-mechanism "Command line only"
package_fixture NotchCore NotchModuleTestSupport "Only for tests"
expect_build 0
expect_build 1 --packages
grep -q 'missing catalog for WidgetsUI' "$TEMP_DIR/output"

for helper in automation widgets triggers extras; do
    mkdir -p "$TEMP_DIR/targets/Modules/$helper"
    printf '{"sourceLanguage":"en","strings":{},"version":"1.1"}' > "$TEMP_DIR/targets/Modules/$helper/Localizable.xcstrings"
done
catalog '"Plain":{},"%lld items in %@":{},"Done":{},"Typed title":{},"Add widget":{}'
expect_build 1 --packages
grep -q '5 key(s) the compiler names are missing' "$TEMP_DIR/output"
grep -q '"Add widget" is not in the WidgetsUI catalog' "$TEMP_DIR/output"
grep -q '"History" is not in the NotchClipboard catalog' "$TEMP_DIR/output"

# Out-of-date package builds block a sync before it touches any catalog.
stamp 2000000000 "$TEMP_DIR/packages/ThawTriggers/Sources/TriggersCore/Feature.swift"
if python3 "$TEMP_DIR/scripts/string-catalog.py" sync "$DERIVED" --packages > "$TEMP_DIR/output" 2>&1; then
    echo 'Sync accepted stale package outputs' >&2
    exit 1
fi
grep -q 'packages/ThawTriggers/Sources/TriggersCore/Feature.swift' "$TEMP_DIR/output"
if grep -q 'History' "$TEMP_DIR/Thaw/Resources/Localizable.xcstrings"; then
    echo 'Sync modified a catalog before checking package freshness' >&2
    exit 1
fi
stamp 2100000000 "$OBJECTS/TriggersCore.build/Objects-normal/arm64/Feature.stringsdata"

# The real tool is present on macOS. Portable check-build tests above also run on Linux.
if command -v xcrun >/dev/null && xcrun --find xcstringstool >/dev/null 2>&1; then
    python3 "$TEMP_DIR/scripts/string-catalog.py" sync "$DERIVED" --packages > "$TEMP_DIR/output" 2>&1
    expect_build 0 --packages
    grep -q 'all 10 keys' "$TEMP_DIR/output"
    python3 - "$TEMP_DIR" <<'PY'
import json, sys
from pathlib import Path
root = Path(sys.argv[1])
def keys(folder):
    return set(json.loads((root / folder / "Localizable.xcstrings").read_text())["strings"])
assert keys("Thaw/Resources") == {"Plain", "%lld items in %@", "Done", "Typed title", "Add widget", "History"}
for name, key in [("widgets", "Add widget"), ("triggers", "Check rule"), ("automation", "Automation"), ("extras", "Extra")]:
    assert keys("targets/Modules/" + name) == {key}
PY
fi

echo "test-string-catalog: ok"
