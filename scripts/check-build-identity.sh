#!/bin/sh
# Checks the identity every build of the app gets: the Developer ID signed Debug and Release apps keep
# com.amanthanvi.rebrab.dev and com.amanthanvi.rebrab, and any build with CODE_SIGNING_ALLOWED=NO is
# com.amanthanvi.rebrab-test, so a test host never shares TCC records, an instance check, a log
# subsystem, an app group or a URL scheme with a signed app. The mechanism journal and mechanism.lock under
# ~/Library/Application Support/Rebrab are shared by every build on purpose (the journal records the original system-wide
# values, the lock serializes whichever build writes them); grants are per build, so a test identity can't write without
# its own. Reads build settings only; builds nothing.
# Usage: scripts/check-build-identity.sh   (run from anywhere; needs xcodebuild)
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
cd "$ROOT"
failures=0
work=$(mktemp -d)
running=
cleanup() {
    # Stops only the xcodebuild calls this run started and hasn't waited for.
    for pid in $running; do kill "$pid" 2>/dev/null || :; done
    wait
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# -showBuildSettings first resolves every Swift package a project names, cloning any it lacks. That was most of this
# check's time, and packages set none of the app's build settings. So read a copy of the project that differs in two
# ways: it names no packages, and projectDirPath points here so relative paths (an .xcconfig, SRCROOT) still resolve.
mkdir "$work/Thaw.xcodeproj"
plutil -convert xml1 -o "$work/project.xml" Thaw.xcodeproj/project.pbxproj
python3 - "$work/project.xml" "$work/Thaw.xcodeproj/project.pbxproj" "$ROOT" <<'PY'
import plistlib
import sys

source, copy, root = sys.argv[1:]
with open(source, "rb") as file:
    project = plistlib.load(file)
for item in project["objects"].values():
    item.pop("packageReferences", None)
    item.pop("packageProductDependencies", None)
project["objects"][project["rootObject"]]["projectDirPath"] = root
with open(copy, "wb") as file:
    plistlib.dump(project, file)
PY

setting() { # <target> <key>
    awk -v target="$1" -v key="$2" '
        /^Build settings for action .* and target / { selected = ($NF == target ":") }
        selected && $1 == key && $2 == "=" {
            sub("^[[:space:]]*" key " = ", "")
            print
            exit
        }
    ' "$settings_file"
}

read_settings() { # <configuration> <mode>; runs in the background, writing only to files of its own
    configuration=$1 mode=$2
    if [ "$mode" = unsigned ]; then set -- CODE_SIGNING_ALLOWED=NO; else set --; fi
    # Xcode makes a DerivedData folder for every project path it opens. Kept in $work, it's deleted with the rest.
    xcodebuild -scmProvider system -packageAuthorizationProvider netrc -project "$work/Thaw.xcodeproj" \
        -IDECustomDerivedDataLocation="$work/DerivedData-$configuration-$mode" \
        -target Thaw -target ThawControls -target MenuBarCaptureService -target ThawTests \
        -configuration "$configuration" -showBuildSettings "$@" > "$work/$configuration-$mode" 2>/dev/null &
    running="$running$! "
}

expect() { # <label> <expected> <actual>
    if [ "$2" = "$3" ]; then
        printf 'ok    %s = %s\n' "$1" "$3"
    else
        printf 'FAIL  %s: expected "%s", got "%s"\n' "$1" "$2" "$3" >&2
        failures=$((failures + 1))
    fi
}

check() { # <configuration> <mode> <bundle id> <name> <scheme>; call in the order the settings were started
    configuration=$1 mode=$2 id=$3 name=$4 scheme=$5
    label="$configuration $mode"
    settings_file="$work/$configuration-$mode"
    pid=${running%% *}
    status=0
    wait "$pid" || status=$?
    running=${running#* }
    if [ "$status" -ne 0 ]; then
        printf 'FAIL  %s: xcodebuild could not read build settings\n' "$label" >&2
        failures=$((failures + 1))
        return
    fi
    app_id=$(setting Thaw PRODUCT_BUNDLE_IDENTIFIER)
    expect "$label bundle id" "$id" "$app_id"
    expect "$label name" "$name" "$(setting Thaw PRODUCT_NAME)"
    expect "$label display name" "$name" "$(setting Thaw INFOPLIST_KEY_CFBundleDisplayName)"
    expect "$label url scheme" "$scheme" "$(setting Thaw REBRAB_URL_SCHEME)"
    expect "$label app group" "3SW53F7NYJ.$id" "$(setting Thaw REBRAB_APP_GROUP)"
    expect "$label capture service" "$id.MenuBarCaptureService" \
        "$(setting MenuBarCaptureService PRODUCT_BUNDLE_IDENTIFIER)"
    controls_id=$(setting ThawControls PRODUCT_BUNDLE_IDENTIFIER)
    expect "$label controls extension" "$id.ThawControls" "$controls_id"
    expect "$label controls app group" "3SW53F7NYJ.$id" "$(setting ThawControls REBRAB_APP_GROUP)"
    # CI can run an unsigned test host on an older image. Distribution must enforce the supported floor.
    if [ "$mode" = signed ]; then floor=27.2; else floor=27.0; fi
    for target in Thaw ThawControls MenuBarCaptureService; do
        expect "$label $target minimum macOS" "$floor" "$(setting "$target" MACOSX_DEPLOYMENT_TARGET)"
        expect "$label $target architecture" arm64 "$(setting "$target" ARCHS)"
    done
    host=$(setting ThawTests TEST_HOST)
    expect "$label test host" "$name.app/Contents/MacOS/$name" "${host#"$(setting ThawTests BUILT_PRODUCTS_DIR)"/}"
}

# The calls run side by side: with no packages to clone, they share only the copied project, which they just read.
# Each check waits for its own call, so results keep this order and a call that fails is reported as its own.
read_settings Debug signed
read_settings Release signed
read_settings Debug unsigned
read_settings Release unsigned

check Debug signed com.amanthanvi.rebrab.dev Rebrab rebrab
check Release signed com.amanthanvi.rebrab Rebrab rebrab
check Debug unsigned com.amanthanvi.rebrab-test "Rebrab Test" rebrab-test
check Release unsigned com.amanthanvi.rebrab-test "Rebrab Test" rebrab-test

if [ "$failures" -ne 0 ]; then
    printf 'check-build-identity: %s check(s) failed.\n' "$failures" >&2
    exit 1
fi
echo "check-build-identity: every build keeps its identity."
