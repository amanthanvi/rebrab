#!/bin/sh
# Builds the app's tests in the shared derived data, then runs them from a copy, so the next build can start while
# they run: a full run spends about 10 minutes on tests and needs the derived data for none of it.
#
#   sh scripts/test-app.sh                                            every test
#   sh scripts/test-app.sh ThawTests/SwapToggleTests ThawTests/...    only the suites named
#
# The build holds build-lock.sh's xcodebuild lane and the run its tests lane, so runs started this way go one at a time.
# A plain `xcodebuild test` in the xcodebuild lane can still run beside one. The copy is an APFS clone, which takes no
# space until a file changes, and is removed when the run ends; a failed run leaves its result bundle in the temporary
# folder and prints the path. Unsigned Debug, without menu bar setup (AGENTS.md, Build and test): a test that needs real
# drawing or a signed app can't run this way.
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
cd "$ROOT"
common=$(git rev-parse --path-format=absolute --git-common-dir)
build_root="$(dirname -- "$common")/.build"
products="$build_root/xcode-derived/Build/Products"
destination='platform=macOS,arch=arm64'

if [ "${1:-}" = --build-and-copy ]; then
    # Inside the xcodebuild lane. The copy is made before the lane is let go: the next build overwrites the products.
    run=$2
    xcodebuild build-for-testing -scmProvider system -packageAuthorizationProvider netrc \
        -project Thaw.xcodeproj -scheme Thaw -configuration Debug -destination "$destination" \
        -derivedDataPath "$build_root/xcode-derived" CODE_SIGNING_ALLOWED=NO
    plan=$(ls -t "$products"/Thaw_*.xctestrun | head -1)
    [ -n "$plan" ] || { echo "test-app: the build made no test run plan" >&2; exit 1; }
    cp -Rc "$products/Debug" "$run/Debug"
    cp "$plan" "$run/Thaw.xctestrun"
    exit 0
fi

only=
for name in "$@"; do
    case "$name" in
        *[!A-Za-z0-9_/\(\):.]*) suite= ;;
        ThawTests/?*) suite=${name#ThawTests/} suite=${suite%%/*} ;;
        *) suite= ;;
    esac
    # xcodebuild ignores a name it doesn't know and still succeeds, so a file's name or a typo would pass untested.
    if [ -z "$suite" ] || ! grep -rqE "(struct|class|enum|actor) $suite([^A-Za-z0-9_]|\$)" ThawTests; then
        echo "test-app: no suite for $name; name the type, as in ThawTests/SwapToggleTests" >&2
        exit 2
    fi
    only="$only -only-testing:$name"
done
task=${BUILD_LOCK_TASK:-$(basename "$ROOT")}

# A folder of its own for each run, so two runs from one checkout don't replace each other's copy.
mkdir -p "$build_root/app-tests"
run=$(mktemp -d "$build_root/app-tests/XXXXXX")
trap 'rm -rf "$run"' EXIT
trap 'exit 130' INT TERM HUP
BUILD_LOCK_LANE=xcodebuild BUILD_LOCK_TASK="$task (build)" \
    sh scripts/build-lock.sh sh scripts/test-app.sh --build-and-copy "$run"

status=0
# The identifiers were checked above, so splitting them on spaces is safe.
# shellcheck disable=SC2086
BUILD_LOCK_LANE=tests BUILD_LOCK_TASK="$task (tests)" TEST_RUNNER_XCODE_RUNNING_FOR_PREVIEWS=1 \
    sh scripts/build-lock.sh xcodebuild test-without-building -xctestrun "$run/Thaw.xctestrun" \
    -destination "$destination" -parallel-testing-enabled NO -resultBundlePath "$run/Tests.xcresult" $only || status=$?
if [ "$status" -ne 0 ] && [ -d "$run/Tests.xcresult" ]; then
    kept="${TMPDIR:-/tmp}/rebrab-tests-$(basename "$run").xcresult"
    mv "$run/Tests.xcresult" "$kept"
    echo "test-app: the run failed; its results are in $kept" >&2
fi
exit "$status"
