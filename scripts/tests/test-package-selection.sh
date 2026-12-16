#!/bin/sh
# Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd -P)
temp=$(mktemp -d)
trap 'rm -rf -- "$temp"' EXIT
mkdir -p "$temp/bin" "$temp/scripts"
cp "$root/scripts/test-packages.sh" "$temp/scripts/"
for tests in "$root"/packages/*/Tests; do
    [ -d "$tests" ] || continue
    mkdir -p "$temp/packages/$(basename "$(dirname "$tests")")/Tests"
done
mkdir -p "$temp/packages/NoTests" "$temp/packages/NewPackage/Tests"

cat > "$temp/bin/swift" <<'STUB'
#!/bin/sh
set -eu
case "$1" in
    package) test "$2" = resolve ;;
    test)
        test "$2" = --package-path
        printf '%s\n' "$3" >> "$SELECTION"
        test "$3" != "${FAIL_PACKAGE:-}"
        ;;
    *) exit 2 ;;
esac
STUB
chmod +x "$temp/bin/swift"
export PATH="$temp/bin:$PATH"
export LC_ALL=C
cd "$temp"
run() {
    SELECTION=$1
    export SELECTION
    shift
    sh scripts/test-packages.sh "$@" > /dev/null
}
for dir in packages/*/Tests; do
    printf '%s\n' "${dir%/Tests}"
done | sort > expected
run all
run debug --ci-job Debug
run release --ci-job Release
sort all > actual
cmp expected actual
sort debug release > actual
cmp expected actual
grep -Fxq packages/NotchNowPlaying debug
grep -Fxq packages/ThawWidgets debug
grep -Fxq packages/NewPackage release

run named ThawWidgets MenuBarControl
printf '%s\n' packages/ThawWidgets packages/MenuBarControl > expected
cmp expected named
if FAIL_PACKAGE=packages/ThawWidgets run failed ThawWidgets MenuBarControl 2>/dev/null; then
    echo "A failed package returned success." >&2
    exit 1
fi
cmp expected failed
reject() {
    if run invalid --ci-job "$@" 2>/dev/null; then
        echo "Invalid CI selection was accepted." >&2
        exit 1
    fi
}
reject
reject BadJob
reject Debug ThawLayout
test ! -e invalid
echo "Every package ran exactly once across both CI selections."
