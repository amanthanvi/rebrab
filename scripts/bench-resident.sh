#!/usr/bin/env bash
# Runs the installed Rebrab Dev through its resident memory benchmark on the live menu bar and prints
# the footprint at each stage. Exits 1 when a stage is over its budget or the run did not finish.
# The stages and budgets are in Thaw/App/ResidentBench.swift.
#
# Usage:
#   ./scripts/bench-resident.sh
set -euo pipefail

APP_NAME="Rebrab Dev"
APP="/Applications/$APP_NAME.app"
EXECUTABLE="$APP/Contents/MacOS/$APP_NAME"
# A run takes about three minutes; a first scan that never settles gives up after two.
TIMEOUT_SECONDS=420

if [[ ! -d "$APP" ]]; then
    echo "error: $APP is not installed. Build and install it with ./scripts/devrun.sh first." >&2
    exit 1
fi
# The benchmark measures a fresh launch, and a second copy would only hand over to the first.
app_identity() {
    local fields owner
    fields=$(ps -ww -p "$1" -o lstart= -o uid= -o comm=) || return 1
    [[ "$fields" == *" $EXECUTABLE" ]] || return 1
    owner=${fields% "${EXECUTABLE}"}
    [[ "${owner##* }" == "$UID" ]] || return 1
    printf '%s\n' "$fields"
}

find_app_pid() {
    local pid candidates found=""
    candidates=$(pgrep -x -u "$UID" "$APP_NAME") || return $?
    for pid in $candidates; do
        if app_identity "$pid" >/dev/null; then
            [[ -z "$found" ]] || return 2
            found=$pid
        fi
    done
    [[ -n "$found" ]] || return 1
    printf '%s\n' "$found"
}

existing=0
find_app_pid >/dev/null || existing=$?
if [[ "$existing" -ne 1 ]]; then
    echo "error: could not confirm $APP_NAME is stopped. Quit it, then run this again." >&2
    exit 1
fi

token=$(uuidgen | tr '[:lower:]' '[:upper:]')
log=$(mktemp -t thaw-bench-resident)
app_pid=""
identity=""
opener=""

acknowledged_pid() {
    awk -v token="$token" '
        $1 == "RESIDENT" && $2 == "START" && $3 == token && NF == 4 && $4 ~ /^[1-9][0-9]*$/ {
            pid = $4
            count++
        }
        END { if (count == 1) print pid; else exit 1 }
    ' "$log"
}

owns_log() {
    [[ "$(lsof -a -t -p "$1" -d 1 "$log" 2>/dev/null)" == "$1" ]]
}

is_launched_app() {
    [[ -n "$app_pid" && -n "$identity" && "$(app_identity "$app_pid")" == "$identity" ]] && owns_log "$app_pid"
}

stop_child() {
    local parent
    parent=$(ps -p "$1" -o ppid=) || return 0
    if [[ "${parent//[[:space:]]/}" == "$$" ]]; then
        kill -KILL "$1" 2>/dev/null || true
    fi
}

stop_launched_app() {
    if ! is_launched_app; then
        echo "Could not identify the launched $APP_NAME process. It may still be running." >&2
        return 0
    fi
    local request deadline
    # Ask AppKit to terminate this PID, without a bundle-ID lookup or waiting for AppleScript.
    osascript -l JavaScript -e 'ObjC.import("AppKit")' \
        -e "\$.NSRunningApplication.runningApplicationWithProcessIdentifier($app_pid).terminate" >/dev/null 2>&1 &
    request=$!
    deadline=$((SECONDS + 8))
    while is_launched_app && [[ "$SECONDS" -lt "$deadline" ]]; do sleep 0.25; done
    stop_child "$request"
    if is_launched_app; then
        kill -TERM "$app_pid" 2>/dev/null || true
        deadline=$((SECONDS + 3))
        while is_launched_app && [[ "$SECONDS" -lt "$deadline" ]]; do sleep 0.25; done
        if is_launched_app; then
            printf 'error: %s (PID %s) is still running after the quit request and SIGTERM.\n' "$APP_NAME" "$app_pid" >&2
        fi
    fi
}

cleanup() {
    local result=$?
    trap '' INT TERM HUP
    if [[ -n "$opener" ]]; then stop_child "$opener"; fi
    if [[ "$result" -eq 0 ]]; then
        rm -f "$log"
    else
        printf 'Benchmark log retained at %s\n' "$log" >&2
    fi
}
trap cleanup EXIT
trap 'stop_launched_app; exit 130' INT TERM HUP

echo "Running $APP_NAME's resident memory benchmark on the live menu bar. This takes about three minutes."
# Launched through LaunchServices so the app, not this terminal, holds its own permissions.
open -W -n -a "$APP" --stdout "$log" --args --bench-resident --bench-resident-token "$token" &
opener=$!
deadline=$((SECONDS + TIMEOUT_SECONDS))
timed_out=no
while kill -0 "$opener" 2>/dev/null; do
    if [[ -z "$app_pid" ]] && candidate=$(acknowledged_pid) &&
        candidate_identity=$(app_identity "$candidate") && owns_log "$candidate"; then
        app_pid=$candidate
        identity=$candidate_identity
    fi
    if [[ "$SECONDS" -ge "$deadline" ]]; then
        timed_out=yes
        echo "error: the benchmark exceeded $TIMEOUT_SECONDS seconds." >&2
        stop_launched_app
        break
    fi
    sleep 0.25
done

printf '%-16s %10s %8s  %s\n' "Stage" "MiB" "Budget" "Result"
awk '
    $1 == "RESIDENT" && $4 == "MiB" { printf "%-16s %10s %8s  %s\n", $2, $3, $6, ($3 > $6 ? "over" : "ok") }
    $1 == "RESIDENT" && $3 == "unreadable" { printf "%-16s %10s %8s  %s\n", $2, "?", $5, "unreadable" }
' "$log"

verdict=$(grep -E '^RESIDENT (PASS|FAIL)' "$log" | tail -n 1 || true)
[[ "$timed_out" == no ]] || exit 1
if [[ -z "$verdict" ]]; then
    echo "error: the benchmark did not finish within $TIMEOUT_SECONDS seconds or $APP_NAME quit early." >&2
    exit 1
fi
echo "${verdict#RESIDENT }"
[[ "$verdict" == "RESIDENT PASS" ]]
