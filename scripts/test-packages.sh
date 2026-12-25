#!/bin/sh
# Runs the test target of every package under packages/, or of the ones named.
#
#   sh scripts/test-packages.sh
#   sh scripts/test-packages.sh ThawLayout ThawCapture
#
# CI splits the same set between its two macOS jobs. The job name selects
# packages only. SwiftPM runs the tests in its usual Debug configuration.
# A failed package does not prevent the remaining packages from running.
#
# All packages build into one folder, packages/.build, so a dependency they share
# (ThawUI, NotchCore, MenuBarModel, ThawModuleKit and the checkouts) is compiled
# once, not once per package. Delete that folder when the task ends.
set -u

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P) || exit 1
cd "$ROOT" || exit 1
SCRATCH="$ROOT/packages/.build"

job=
if [ "${1:-}" = --ci-job ]; then
    if [ "$#" -ne 2 ] || { [ "$2" != Debug ] && [ "$2" != Release ]; }; then
        echo "Usage: sh scripts/test-packages.sh --ci-job Debug|Release" >&2
        exit 2
    fi
    job=$2
    shift 2
fi

if [ "$#" -eq 0 ]; then
    for dir in packages/*/Tests; do
        [ -d "$dir" ] || continue
        parent=${dir%/Tests}
        name=${parent##*/}
        # Only the Debug build supplies the adapter. Widgets balances the
        # shorter Release build against the longer hosted tests in Debug.
        case "$name" in
            NotchNowPlaying|ThawWidgets) assigned=Debug ;;
            *) assigned=Release ;;
        esac
        if [ -z "$job" ] || [ "$job" = "$assigned" ]; then
            set -- "$@" "$name"
        fi
    done
    if [ "$#" -eq 0 ]; then
        echo "No packages with tests found for this run." >&2
        exit 1
    fi
fi

failed=""
for name in "$@"; do
    if [ ! -d "packages/$name/Tests" ]; then
        echo "error: packages/$name has no Tests folder" >&2
        failed="$failed $name"
        continue
    fi
    # In GitHub Actions each package's log folds into its own group.
    [ -n "${GITHUB_ACTIONS:-}" ] && echo "::group::swift test packages/$name"
    # Resolve first, retrying: a hosted runner's clone of a dependency from GitHub
    # sometimes fails once, and that should not count as a test failure.
    attempt=1
    until swift package resolve --package-path "packages/$name" --scratch-path "$SCRATCH"; do
        if [ "$attempt" -ge 3 ]; then
            break
        fi
        echo "warning: resolving packages/$name failed (attempt $attempt of 3); retrying in $((attempt * 10)) s" >&2
        sleep $((attempt * 10))
        attempt=$((attempt + 1))
    done
    swift test --package-path "packages/$name" --scratch-path "$SCRATCH"
    status=$?
    [ -n "${GITHUB_ACTIONS:-}" ] && echo "::endgroup::"
    if [ "$status" -ne 0 ]; then
        echo "error: tests failed in packages/$name" >&2
        failed="$failed $name"
    fi
done

if [ -n "$failed" ]; then
    echo "Failed packages:$failed" >&2
    exit 1
fi
echo "All package tests passed."
