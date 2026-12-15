#!/usr/bin/env bash
# Fails when a string literal the app shows (String(localized:), Text, Button and the other SwiftUI
# labels in Thaw/) has no key in Thaw/Resources/Localizable.xcstrings (#330). Needs Xcode, not a build.
set -euo pipefail
exec python3 "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/string-catalog.py" check
