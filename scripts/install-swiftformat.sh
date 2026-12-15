#!/bin/sh
set -eu

# Installs the SwiftFormat version pinned in .swiftformat-version from the
# official release, so local runs and CI format the same way.

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
IFS= read -r VERSION < "$ROOT/.swiftformat-version"
TARGET=${1:-"$HOME/.local/bin"}

case "$(uname -s)/$(uname -m)" in
    Darwin/*) ASSET=swiftformat.zip BINARY=swiftformat ;;
    Linux/x86_64) ASSET=swiftformat_linux.zip BINARY=swiftformat_linux ;;
    Linux/aarch64) ASSET=swiftformat_linux_aarch64.zip BINARY=swiftformat_linux_aarch64 ;;
    *)
        echo "error: no SwiftFormat release for $(uname -s) $(uname -m)." >&2
        exit 1
        ;;
esac

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
curl --proto "=https" --proto-redir "=https" -fsSL --retry 3 -o "$TMP/swiftformat.zip" \
    "https://github.com/nicklockwood/SwiftFormat/releases/download/$VERSION/$ASSET"
# SHA-256 of each upstream SwiftFormat 0.64.6 artifact. Review alongside the version pin.
case "$ASSET" in
    swiftformat.zip) expected=70e6b2057647fb1c54d620ebbb6649274de56534c57f91f67461a129ebaaba3e ;;
    swiftformat_linux.zip) expected=5b9b03a383409a4bf60b0cacd6b18fb36fc3fbacd8b8af156a2865b80ff20ebe ;;
    swiftformat_linux_aarch64.zip) expected=f9e402654355faa4020c5fa7431dd1be2c5daa9cea93b936c2675011b2e99fd7 ;;
esac
if command -v sha256sum >/dev/null 2>&1; then
    (cd "$TMP" && printf '%s  swiftformat.zip\n' "$expected" | sha256sum -c -)
else
    (cd "$TMP" && printf '%s  swiftformat.zip\n' "$expected" | shasum -a 256 -c -)
fi
unzip -q "$TMP/swiftformat.zip" -d "$TMP"

mkdir -p "$TARGET"
install -m 0755 "$TMP/$BINARY" "$TARGET/swiftformat"
INSTALLED=$("$TARGET/swiftformat" --version)
[ "$INSTALLED" = "$VERSION" ] || {
    echo "error: installed SwiftFormat $INSTALLED does not match the pinned $VERSION." >&2
    exit 1
}
echo "SwiftFormat $INSTALLED installed in $TARGET"
