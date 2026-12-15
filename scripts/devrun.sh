#!/usr/bin/env bash
# Builds Rebrab and installs it as /Applications/Rebrab Dev.app
# (com.amanthanvi.rebrab.dev), next to any released Rebrab.
#
# macOS 27 attributes a status item to its app only when the app runs from
# /Applications. Run from DerivedData, Rebrab's own icon vanishes on hide.
#
# Full output is saved in a temporary directory outside the checkout.
# Diagnostic logging uses the saved preference, or the build's default.
#
# Without the team's signing setup, the build retries with a local signature.
#
# Usage:
#   ./scripts/devrun.sh                  # Release
#   ./scripts/devrun.sh --debug          # Debug, for the debugger
#   ./scripts/devrun.sh --ad-hoc         # sign locally without trying the team first
#   ./scripts/devrun.sh --skip-packages  # skip explicit package resolution
#   ./scripts/devrun.sh --verbose        # stream raw command output too
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
SCRIPT_PATH="$SCRIPT_DIR/$(basename "$0")"
cd "$SCRIPT_DIR/.."

PROJECT="Thaw.xcodeproj"
SCHEME="Thaw"
CONFIG="Release"
APP_NAME="Rebrab Dev"
DEST="/Applications/$APP_NAME.app"
BUNDLE_ID="com.amanthanvi.rebrab.dev"
EXECUTABLE="$DEST/Contents/MacOS/$APP_NAME"
PROCESS_PATTERN="^${DEST//./\\.}/Contents/MacOS/$APP_NAME( |$)"
AD_HOC=0
SKIP_PACKAGES=0
VERBOSE=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --debug) CONFIG="Debug" ;;
        --release) CONFIG="Release" ;;
        --ad-hoc) AD_HOC=1 ;;
        --skip-packages) SKIP_PACKAGES=1 ;;
        --verbose) VERBOSE=1 ;;
        -h | --help)
            awk 'NR > 1 { if ($0 !~ /^#/) exit; sub(/^# ?/, ""); print }' "$SCRIPT_PATH"
            exit 0
            ;;
        *)
            echo "Unknown option: $1 (try --help)" >&2
            exit 2
            ;;
    esac
    shift
done

LOG_ROOT=${TMPDIR:-/tmp}
LOG_DIR=$(mktemp -d "${LOG_ROOT%/}/devrun.XXXXXX")
LOG="$LOG_DIR/build.log"
BUILD_SETTINGS="$LOG_DIR/build-settings.txt"
BUILD_ATTEMPT="$LOG_DIR/build-attempt.log"
PID_FILE="$LOG_DIR/app.pid"
: > "$LOG"
# Keep warnings visible while stage output is redirected to the log.
exec 3>&2

printf '%s · %s\nLog: %s\n\n' "$APP_NAME" "$CONFIG" "$LOG"
export MENU_BAR_MODEL_PATH="$PWD/packages/MenuBarModel"

# The suffixes rename the app, its XPC service and the controls extension.
PACKAGE_ARGS=(-scmProvider system -packageAuthorizationProvider netrc -onlyUsePackageVersionsFromResolvedFile)
BUILD_ARGS=(
    -project "$PROJECT"
    -scheme "$SCHEME"
    -configuration "$CONFIG"
    -destination 'platform=macOS'
    "${PACKAGE_ARGS[@]}"
    -hideShellScriptEnvironment
    -skipPackageUpdates
    THAW_BUNDLE_ID_SUFFIX=.dev
    "THAW_PRODUCT_NAME_SUFFIX= Dev"
)
# Library validation can reject an embedded framework that has no Team ID.
AD_HOC_ARGS=(DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- PROVISIONING_PROFILE_SPECIFIER= RUNTIME_EXCEPTION_DISABLE_LIBRARY_VALIDATION=YES)
SIGNING_FAILURE='requires a development team|No signing certificate|No Account for Team|No profiles for'
if [[ "$AD_HOC" -eq 1 ]]; then
    BUILD_ARGS+=("${AD_HOC_ARGS[@]}")
fi

show_failure() {
    local label=$1 status=$2 elapsed=$3 first_line=$4
    printf '\n%s: failed (%ss, exit %s).\n' "$label" "$elapsed" "$status" >&2
    tail -n "+$first_line" "$LOG" > "$LOG_DIR/failure.log"
    if grep -Ei -A 2 'error:|fatal:|BUILD FAILED|Permission denied|No such file|not found' \
        "$LOG_DIR/failure.log" > "$LOG_DIR/diagnostics.txt"; then
        tail -n 20 "$LOG_DIR/diagnostics.txt" >&2
    else
        tail -n 30 "$LOG_DIR/failure.log" >&2
    fi
    printf '\nFull log: %s\n' "$LOG" >&2
}

run_stage() {
    local quiet=0
    if [[ "$1" == --quiet ]]; then quiet=1; shift; fi
    local label=$1 started=$SECONDS status=0 first_line
    local -a pipeline_status
    shift
    if [[ "$quiet" -eq 0 || "$VERBOSE" -eq 1 ]]; then
        printf '%s...\n' "$label"
    fi
    printf '\n== %s ==\n' "$label" >> "$LOG"
    first_line=$(( $(wc -l < "$LOG") + 1 ))
    if [[ "$VERBOSE" -eq 1 ]]; then
        if "$@" 2>&1 | tee -a "$LOG"; then
            status=0
        else
            pipeline_status=("${PIPESTATUS[@]}")
            status=${pipeline_status[0]}
            if [[ "$status" -eq 0 ]]; then status=${pipeline_status[1]}; fi
        fi
    elif "$@" >> "$LOG" 2>&1; then
        status=0
    else
        status=$?
    fi
    if [[ "$status" -ne 0 ]]; then
        show_failure "$label" "$status" "$((SECONDS - started))" "$first_line" || true
        exit "$status"
    fi
    if [[ "$quiet" -eq 0 || "$VERBOSE" -eq 1 ]]; then
        printf '%s: done (%ss).\n' "$label" "$((SECONDS - started))"
    fi
}

check_prerequisites() {
    command -v xcodebuild >/dev/null || {
        printf 'error: xcodebuild not found. Install Xcode and select it with xcode-select.\n'
        return 1
    }
    command -v python3 >/dev/null || {
        printf 'error: python3 is required for the exclusive bundle rename.\n'
        return 1
    }
}

build_app() {
    local status=0 products_dir
    # run_stage checks this function's status, so errexit is disabled inside it.
    xcodebuild "${BUILD_ARGS[@]}" build 2>&1 | tee "$BUILD_ATTEMPT"
    status=${PIPESTATUS[0]}
    if [[ "$status" -ne 0 ]]; then
        [[ "$AD_HOC" -eq 0 ]] && grep -Eq "$SIGNING_FAILURE" "$BUILD_ATTEMPT" || return "$status"
        local notice="This Mac can't sign for the Rebrab team, so it's building with a local signature. macOS may ask for permissions again after each rebuild, and some features may not work."
        printf '%s\n' "$notice" >&3
        printf '%s\n' "$notice" >> "$LOG"
        BUILD_ARGS+=("${AD_HOC_ARGS[@]}")
        status=0
        xcodebuild "${BUILD_ARGS[@]}" build || return $?
    fi
    xcodebuild "${BUILD_ARGS[@]}" -showBuildSettings > "$BUILD_SETTINGS" 2>&1 || status=$?
    if [[ "$status" -ne 0 ]]; then
        grep -E '(^| )error:' "$BUILD_SETTINGS" || true
        return "$status"
    fi
    products_dir=$(awk -F' = ' '/ BUILT_PRODUCTS_DIR /{print $2; exit}' "$BUILD_SETTINGS")
    [[ -n "$products_dir" && -d "$products_dir/$APP_NAME.app" ]] || {
        printf 'error: build product not found: %s/%s.app\n' "$products_dir" "$APP_NAME"
        return 1
    }
}

# pgrep locates candidates only. Check the executable and owner independently,
# and compare the start time again before making a quit request to a specific PID.
running_app() {
    local status=0 candidate fields owner
    running_pid=""
    running_identity=""
    candidate=$(pgrep -f "$PROCESS_PATTERN") || status=$?
    if [[ "$status" -eq 1 ]]; then return 0; fi
    if [[ "$status" -ne 0 || ! "$candidate" =~ ^[1-9][0-9]*$ ]]; then
        printf 'error: could not identify a single %s process. Check running copies before installing.\n' "$APP_NAME"
        return 1
    fi
    fields=$(ps -ww -p "$candidate" -o lstart= -o uid= -o comm=) || fields=""
    owner=${fields% "${EXECUTABLE}"}
    if [[ "$fields" != *" $EXECUTABLE" || "${owner##* }" != "$UID" ]]; then
        printf 'error: the running application could not be verified. Quit it before installing.\n'
        return 1
    fi
    running_pid=$candidate
    running_identity=$fields
}

quit_running_app() {
    local pid=$running_pid identity=$running_identity
    running_app || return 1
    [[ -n "$running_pid" ]] || return 0
    if [[ "$pid" != "$running_pid" || "$identity" != "$running_identity" ]]; then
        printf 'error: the running application changed during installation.\n'
        return 1
    fi
    # NSRunningApplication targets one instance. Do not address an arbitrary
    # copy by bundle ID or override a refusal to quit.
    osascript -l JavaScript - "$pid" "$BUNDLE_ID" "$DEST" "$EXECUTABLE" <<'QUIT' || return 1
ObjC.import("AppKit");
function run([pid, identifier, bundle, executable]) {
    const app = $.NSRunningApplication.runningApplicationWithProcessIdentifier(Number(pid));
    if (!app || app.isTerminated || ObjC.unwrap(app.bundleIdentifier) !== identifier ||
        ObjC.unwrap(app.bundleURL.path) !== bundle || ObjC.unwrap(app.executableURL.path) !== executable) {
        throw Error("The running application does not match the installed app.");
    }
    if (!app.terminate) throw Error("Quit request refused.");
}
QUIT
    for _ in {1..16}; do
        running_app || return 1
        [[ -n "$running_pid" ]] || return 0
        [[ "$pid" == "$running_pid" && "$identity" == "$running_identity" ]] || break
        sleep 0.25
    done
    printf 'error: %s is still running. Quit it before installing.\n' "$APP_NAME"
    return 1
}

bundle_identifier() {
    /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null
}

check_install_destination() {
    if [[ -L "$DEST" ]] || { [[ -e "$DEST" ]] && [[ "$(bundle_identifier "$DEST")" != "$BUNDLE_ID" ]]; }; then
        printf 'error: refusing to replace %s; it is not an installed %s bundle.\n' "$DEST" "$BUNDLE_ID" >&2
        return 1
    fi
}

# macOS mv treats an existing directory as a parent and could nest the bundle.
rename_exclusively() {
    python3 -I - "$1" "$2" <<'RENAME'
import ctypes
import os
import sys

rename = ctypes.CDLL(None, use_errno=True).renamex_np
rename.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)
rename.restype = ctypes.c_int
RENAME_EXCL = 0x00000004
if rename(os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), RENAME_EXCL):
    sys.exit("rename: " + os.strerror(ctypes.get_errno()))
RENAME
}

install_app() (
    local stage previous staged install_lock="$DEST.install.lock" owns_lock=0 installed=0
    stage=$(mktemp -d "${DEST}.install.XXXXXX") || return $?
    previous="$stage/previous.app"
    staged="$stage/replacement.app"
    cleanup_install() {
        local status=$?
        trap '' INT TERM HUP
        local keep_stage=0
        if [[ "$installed" -eq 0 && -d "$previous" ]]; then
            if ! rename_exclusively "$previous" "$DEST"; then
                printf 'error: could not restore the previous app; it is saved at %s\n' "$previous" >&2
                keep_stage=1
            fi
        fi
        if [[ "$keep_stage" -eq 0 ]]; then
            rm -rf "$stage" || printf 'warning: could not remove install staging folder %s\n' "$stage" >&2
        fi
        if [[ "$owns_lock" -eq 1 ]]; then rmdir "$install_lock"; fi
        return "$status"
    }
    trap cleanup_install EXIT
    trap 'exit 130' INT TERM HUP

    stage_replacement() {
        ditto "$APP" "$staged" || return $?
        if [[ "$(bundle_identifier "$staged")" != "$BUNDLE_ID" ]]; then
            printf 'error: staged app does not have bundle identifier %s\n' "$BUNDLE_ID" >&2
            return 1
        fi
    }
    acquire_install_lock() {
        local interrupted=0
        trap 'interrupted=1' INT TERM HUP
        if ! mkdir "$install_lock"; then
            printf 'error: could not acquire install lock %s\n' "$install_lock" >&2
            return 1
        fi
        owns_lock=1
        trap 'exit 130' INT TERM HUP
        [[ "$interrupted" -eq 0 ]] || return 130
    }
    replace_app() {
        if [[ -d "$DEST" ]]; then
            rename_exclusively "$DEST" "$previous" || return $?
        fi
        rename_exclusively "$staged" "$DEST" || return $?
        installed=1
    }

    run_stage --quiet 'Stage replacement' stage_replacement
    run_stage --quiet 'Acquire install lock' acquire_install_lock
    run_stage --quiet 'Check install destination' check_install_destination
    run_stage --quiet 'Check running app' running_app
    if [[ -n "$running_pid" ]]; then
        run_stage 'Stop previous app' quit_running_app
    else
        printf 'Stop previous app: not running.\n'
    fi
    run_stage Install replace_app
    run_stage Launch launch_app
)

launch_app() {
    open "$DEST" || return $?
    for _ in {1..20}; do
        running_app || return 1
        if [[ -n "$running_pid" ]]; then
            printf '%s\n' "$running_pid" > "$PID_FILE"
            return 0
        fi
        sleep 0.25
    done
    printf 'error: launch requested, but no running %s process was found within 5 seconds.\n' "$APP_NAME"
    printf 'Check Console for a crash report, or open %s manually.\n' "$DEST"
    return 1
}

report_logging_preference() {
    local saved state source
    if saved=$(defaults read "$BUNDLE_ID" EnableDiagnosticLogging 2> "$LOG_DIR/preferences.log"); then
        source="saved setting"
        case "$saved" in
            1|true|TRUE|yes|YES) state=on ;;
            0|false|FALSE|no|NO) state=off ;;
            *) state=unknown ;;
        esac
    elif grep -q 'does not exist' "$LOG_DIR/preferences.log"; then
        source="$CONFIG default"
        if [[ "$CONFIG" == Debug ]]; then state=on; else state=off; fi
    else
        state=unknown
        source="could not read saved preference; see log"
    fi
    cat "$LOG_DIR/preferences.log" >> "$LOG"
    printf 'Diagnostic logging: %s (%s).\n' "$state" "$source"
    if [[ "$state" == off ]]; then
        printf 'Enable for the next launch: defaults write %s EnableDiagnosticLogging -bool true\n' "$BUNDLE_ID"
    fi
}

run_stage --quiet 'Check prerequisites' check_prerequisites
if [[ "$SKIP_PACKAGES" -eq 0 ]]; then
    run_stage 'Resolve packages' xcodebuild -resolvePackageDependencies -project "$PROJECT" -scheme "$SCHEME" "${PACKAGE_ARGS[@]}"
else
    printf 'Resolve packages: skipped (--skip-packages).\n'
fi
run_stage Build build_app
PRODUCTS_DIR=$(awk -F' = ' '/ BUILT_PRODUCTS_DIR /{print $2; exit}' "$BUILD_SETTINGS")
APP="$PRODUCTS_DIR/$APP_NAME.app"
run_stage --quiet 'Check install destination' check_install_destination
install_app

printf '\nRunning %s (PID %s).\nApp: %s\n' "$APP_NAME" "$(head -n 1 "$PID_FILE")" "$DEST"
report_logging_preference
printf 'Log: %s\n' "$LOG"
