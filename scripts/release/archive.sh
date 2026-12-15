#!/bin/sh
# Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
# Archive only. Uses the local signing identity and never publishes or launches the product.
set -eu
umask 022
if [ "$#" -ne 2 ]; then
    echo 'Usage: sh scripts/release/archive.sh <derived data> <new path ending in .xcarchive>' >&2
    exit 2
fi
case "$2" in
    *.xcarchive) ;;
    *) echo "Expected an .xcarchive destination." >&2; exit 2 ;;
esac
if [ -e "$2" ] || [ -L "$2" ]; then
    echo "Choose a new archive path." >&2
    exit 1
fi
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd -P)
[ "$(pwd -P)" = "$root" ] || { echo "Run from the checkout root." >&2; exit 1; }
[ "$(xcrun --sdk macosx --show-sdk-version)" = 27.2 ] ||
    { echo "Select Xcode with the macOS 27.2 SDK." >&2; exit 1; }
head=$(git rev-parse --verify HEAD)
check_tree() {
    changes=$(git status --porcelain=v1 --untracked-files=normal --ignore-submodules=none)
    [ -z "$changes" ] && [ "$(git rev-parse --verify HEAD)" = "$head" ] ||
        { echo "Release checkout is dirty or changed during the build." >&2; exit 1; }
}
check_tree
./scripts/check-license.sh
python3 -B scripts/check-bundled-notices.py
xcodebuild -scmProvider system -packageAuthorizationProvider netrc \
    -project Thaw.xcodeproj -scheme Thaw -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$1" \
    -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates -hideShellScriptEnvironment \
    -archivePath "$2" ARCHS=arm64 OTHER_CODE_SIGN_FLAGS=--timestamp archive
check_tree
python3 -B scripts/release/audit.py --archive-input --before-notary "$2/Products/Applications/Rebrab.app"
