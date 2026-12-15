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
# -showBuildSettings resolves the Swift packages. Without a checkout folder of our own it clones them
# (about 170 MB) into a new folder under ~/Library/Developer/Xcode/DerivedData for every checkout path
# it runs from, and nothing ever deletes those. Keep them under .build, which the repo's hygiene rules
# already cover.
PACKAGES="$ROOT/.build/identity-check-packages"
settings_file=$(mktemp)
trap 'rm -f "$settings_file"' EXIT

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

expect() { # <label> <expected> <actual>
    if [ "$2" = "$3" ]; then
        printf 'ok    %s = %s\n' "$1" "$3"
    else
        printf 'FAIL  %s: expected "%s", got "%s"\n' "$1" "$2" "$3" >&2
        failures=$((failures + 1))
    fi
}

check() { # <configuration> <flag> <bundle id> <name> <scheme>; flag is "signed" or an override
    configuration=$1 mode=$2 id=$3 name=$4 scheme=$5
    if [ "$mode" = unsigned ]; then set -- CODE_SIGNING_ALLOWED=NO; else set --; fi
    label="$configuration $mode"
    # Reading all four targets together makes Xcode resolve packages once per configuration and signing mode.
    if ! xcodebuild -scmProvider system -packageAuthorizationProvider netrc -project Thaw.xcodeproj \
        -clonedSourcePackagesDirPath "$PACKAGES" -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates \
        -target Thaw -target ThawControls -target MenuBarCaptureService -target ThawTests \
        -configuration "$configuration" -showBuildSettings "$@" > "$settings_file" 2>/dev/null; then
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

check Debug signed com.amanthanvi.rebrab.dev Rebrab rebrab
check Release signed com.amanthanvi.rebrab Rebrab rebrab
check Debug unsigned com.amanthanvi.rebrab-test "Rebrab Test" rebrab-test
check Release unsigned com.amanthanvi.rebrab-test "Rebrab Test" rebrab-test

if [ "$failures" -ne 0 ]; then
    printf 'check-build-identity: %s check(s) failed.\n' "$failures" >&2
    exit 1
fi
echo "check-build-identity: every build keeps its identity."
