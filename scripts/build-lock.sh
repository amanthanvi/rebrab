#!/bin/sh
# Runs one heavy job at a time on a Mac that several checkouts share.
#
#   BUILD_LOCK_TASK="layout tests" sh scripts/build-lock.sh xcodebuild ...
#   BUILD_LOCK_LANE=packages BUILD_LOCK_TASK="layout packages" sh scripts/build-lock.sh sh scripts/test-packages.sh
#
# Waits its turn, runs the command, and lets the next one in when it ends, however it ends. The exit status is the
# command's. Lanes, one job each: xcodebuild (the default; whatever writes the shared derived data), packages (swift
# test, which builds in the checkout) and tests (scripts/test-app.sh, a run from its own copy). First come, first served. BUILD_LOCK_PRIORITY=compile puts a short compile
# gate ahead of ordinary jobs. A job started inside a hold of the same lane runs in that hold. A holder or waiter whose
# process is gone is skipped, but not while the job it started still runs. Never delete a live job's lock.
#
# The locks are folders in the main checkout's .build, so every worktree shares them. BUILD_LOCK_ROOT overrides that
# folder and BUILD_LOCK_POLL the seconds between looks; only scripts/tests/test-build-lock.sh needs them.
#
# sh reads a script as it runs. The body is one { } block, parsed whole first, so an edit can't break a waiting job.
{
# When a process started, which tells it from a later one with the same ID.
started() { LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null; }

# Whether process $1 is alive and, if its start $2 was recorded, still the same process.
alive() {
    [ -n "$1" ] && kill -0 "$1" 2>/dev/null && { [ -z "$2" ] || [ "$2" = "$(started "$1")" ]; }
}

# Takes the lane for waiter $1 if its ticket $2 is the oldest live one and nobody holds the lane. Runs under a kernel
# lock (below), so of several waiters that see a dead holder only one replaces its lock.
if [ "${1:-}" = --take ]; then
    trap '' INT TERM HUP # A lock without an owner would block the lane.
    waiter=$2 ticket=$3 lock=$4
    queue="$lock.queue"
    for entry in $(ls "$queue" | sort); do
        alive "${entry##*.}" "$(sed -n 2p "$queue/$entry")" && break
        rm -f "$queue/$entry"
    done
    [ "${entry:-}" = "$ticket" ] || exit 1
    if [ -d "$lock" ]; then
        holder=$(cut -d' ' -f1 "$lock/owner" 2>/dev/null)
        if [ -z "$holder" ]; then
            # Its owner is about to be written, or never will be.
            [ -n "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ] || exit 1
        elif alive "$holder" "$(cat "$lock/started" 2>/dev/null)" ||
            alive "$(sed -n 1p "$lock/job" 2>/dev/null)" "$(sed -n 2p "$lock/job" 2>/dev/null)"; then
            exit 1
        fi
        rm -rf "$lock"
    fi
    mkdir "$lock" 2>/dev/null || exit 1
    started "$waiter" > "$lock/started"
    echo "$waiter $(date -u +%FT%TZ) ${BUILD_LOCK_TASK:-unnamed}" > "$lock/owner"
    exit 0
fi

# Runs the job as a process whose ID the lock records, so a killed wrapper doesn't let the next job in beside it.
if [ "${1:-}" = --run ]; then
    lock=$2
    shift 2
    printf '%s\n' "$$" "$(started "$$")" > "$lock/job"
    exec "$@"
fi

self=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)/$(basename -- "$0")
if [ -n "${BUILD_LOCK_ROOT:-}" ]; then
    root=$BUILD_LOCK_ROOT
else
    # This script's own repository, wherever it is run from.
    common=$(git -C "$(dirname -- "$self")" rev-parse --path-format=absolute --git-common-dir) || exit 1
    root="$(dirname -- "$common")/.build"
fi
case "${BUILD_LOCK_LANE:-xcodebuild}" in
    xcodebuild | packages | tests) lane=${BUILD_LOCK_LANE:-xcodebuild} ;;
    *) echo "build-lock: no lane named $BUILD_LOCK_LANE" >&2; exit 2 ;;
esac
[ "$#" -gt 0 ] || { echo "usage: sh scripts/build-lock.sh <command> [argument ...]" >&2; exit 2; }
lock="$root/$lane.lock.d"
queue="$lock.queue"

# Waiting here for a hold this job is part of would never end.
case ":${BUILD_LOCK_HELD:-}:" in *":$lock:"*) exec "$@" ;; esac

# A ticket sorts by when it was taken; a compile gate's sorts before every ordinary one.
priority=
[ "${BUILD_LOCK_PRIORITY:-}" = compile ] && priority=1
ticket="$priority$(date -u +%Y%m%d%H%M%S).$$"
trap 'rm -f "$queue/$ticket"; [ "$(cut -d" " -f1 "$lock/owner" 2>/dev/null)" != "$$" ] || rm -rf "$lock"' EXIT
trap 'exit 130' INT TERM HUP

told=
while :; do
    # Written again if a cleanup removed it.
    if [ ! -e "$queue/$ticket" ]; then
        mkdir -p "$queue" || exit 1
        printf '%s\n' "$$ ${BUILD_LOCK_TASK:-unnamed}" "$(started "$$")" > "$queue/$ticket"
    fi
    lockf -k "$lock.guard" sh "$self" --take "$$" "$ticket" "$lock" && break
    if [ -z "$told" ]; then
        ahead=$(ls "$queue" | sort | awk -v me="$ticket" '("" $0) < ("" me)' | wc -l | tr -d ' ')
        echo "build-lock: waiting for $(cut -d' ' -f2- "$lock/owner" 2>/dev/null); $ahead ahead in the queue" >&2
        told=1
    fi
    sleep "${BUILD_LOCK_POLL:-3}"
done
rm -f "$queue/$ticket"

# The build system's database only grows. Over 4 GB it goes while this lane is held, and the next build
# starts from the compilation cache. COMPILATION_CACHE_LIMIT_SIZE in the project bounds the cache: Xcode keeps the two
# newest generations and starts one when the last passes about half the limit, so half must hold a full build (2.3 GB).
database="$root/xcode-derived/Build/Intermediates.noindex/XCBuildData/build.db"
if [ "$lane" = xcodebuild ] && [ -f "$database" ] && [ "$(du -sk "$database" | cut -f1)" -gt 4194304 ]; then
    rm -f "$database" "$database-journal"
    echo "build-lock: removed the build database (it was over 4 GB)" >&2
fi

BUILD_LOCK_HELD="${BUILD_LOCK_HELD:-}:$lock" sh "$self" --run "$lock" "$@"
exit $?
}
