#!/bin/sh
# Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd -P)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
package=$root/packages/MenuBarControl
xcrun swiftc -O -whole-module-optimization -swift-version 6 \
    "$package"/Sources/MenuBarControlCore/*.swift "$root/scripts/bench/Resolve.swift" -o "$scratch/resolve"
"$scratch/resolve" "$package/Tests/MenuBarControlCoreTests/Fixtures"
