#!/bin/sh
# Checks the vendored MediaRemote adapter (ADR 0016 §4) against its pin in
# packages/NotchNowPlaying/Adapter/UPSTREAM.
#
#   sh scripts/check-mediaremote-adapter.sh              the folder matches the pin
#   sh scripts/check-mediaremote-adapter.sh --upstream   also fetches the pinned commit and checks the pin
#
# Every file under packages/NotchNowPlaying/Adapter must be README.md, UPSTREAM or a
# file UPSTREAM lists under mediaremote-adapter/, and must be a regular file: anything
# else there would be built into the framework. A listed file must match its upstream
# blob, or, when marked modified, the blob UPSTREAM records for Rebrab's version.
# --upstream needs the network: it fetches the tag, checks that it is the pinned
# commit and that each recorded upstream blob is that commit's, and prints Rebrab's
# change to each modified file.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
ADAPTER="$ROOT/packages/NotchNowPlaying/Adapter"
VENDOR="$ADAPTER/mediaremote-adapter"
LOCK="$ADAPTER/UPSTREAM"

fail() {
    echo "check-mediaremote-adapter: $*" >&2
    exit 1
}

[ -f "$LOCK" ] || fail "missing $LOCK"
repository=$(sed -n 's/^repository //p' "$LOCK")
tag=$(sed -n 's/^tag //p' "$LOCK")
commit=$(sed -n 's/^commit //p' "$LOCK")
[ -n "$repository" ] && [ -n "$tag" ] && [ -n "$commit" ] || fail "UPSTREAM lacks a repository, tag or commit"

status=0
listed=""
tab=$(printf '\t')
while IFS="$tab" read -r blob path flag; do
    case "$blob" in "blob "*) ;; *) continue ;; esac
    blob=${blob#blob }
    listed="${listed}mediaremote-adapter/$path
"
    file="$VENDOR/$path"
    if [ -L "$file" ] || [ ! -f "$file" ]; then
        echo "check-mediaremote-adapter: $path is missing or not a regular file" >&2
        status=1
        continue
    fi
    actual=$(git hash-object -- "$file")
    case "${flag:-}" in
        "")
            if [ "$actual" != "$blob" ]; then
                echo "check-mediaremote-adapter: $path differs from $tag ($commit)" >&2
                status=1
            fi
            ;;
        "modified "*)
            ours=${flag#modified }
            if [ "$actual" != "$ours" ]; then
                echo "check-mediaremote-adapter: $path differs from Rebrab's pinned version $ours" >&2
                status=1
            fi
            ;;
        *)
            echo "check-mediaremote-adapter: unknown flag '$flag' for $path" >&2
            status=1
            ;;
    esac
done < "$LOCK"

# Everything in the folder that isn't a directory, symlinks included.
unexpected=$(cd "$ADAPTER" && find . ! -type d | sed 's|^\./||' | sort | while IFS= read -r path; do
    if [ -L "$path" ] || [ ! -f "$path" ]; then
        echo "$path (not a regular file)"
        continue
    fi
    if [ "$path" = README.md ] || [ "$path" = UPSTREAM ]; then
        continue
    fi
    printf '%s' "$listed" | grep -qxF -- "$path" || echo "$path"
done)
if [ -n "$unexpected" ]; then
    echo "check-mediaremote-adapter: not allowed in packages/NotchNowPlaying/Adapter:" >&2
    echo "$unexpected" >&2
    status=1
fi
[ "$status" -eq 0 ] || exit 1

if [ "${1:-}" = "--upstream" ]; then
    scratch=$(mktemp -d "${TMPDIR:-/tmp}/mediaremote-adapter-check.XXXXXX")
    trap 'rm -rf -- "$scratch"' EXIT
    git -C "$scratch" init -q
    git -C "$scratch" fetch -q --depth 1 "$repository" "refs/tags/$tag"
    fetched=$(git -C "$scratch" rev-parse 'FETCH_HEAD^{commit}')
    [ "$fetched" = "$commit" ] || fail "$tag is $fetched upstream, not the pinned $commit"
    while IFS="$tab" read -r blob path flag; do
        case "$blob" in "blob "*) ;; *) continue ;; esac
        blob=${blob#blob }
        upstream=$(git -C "$scratch" rev-parse "FETCH_HEAD:$path" 2>/dev/null || true)
        if [ "$upstream" != "$blob" ]; then
            echo "check-mediaremote-adapter: UPSTREAM records $blob for $path, but $commit has ${upstream:-nothing}" >&2
            status=1
        elif [ -n "${flag:-}" ]; then
            echo "Rebrab's change to $path:"
            git -C "$scratch" show "FETCH_HEAD:$path" > "$scratch/upstream-file"
            diff -u "$scratch/upstream-file" "$VENDOR/$path" || true
        fi
    done < "$LOCK"
    [ "$status" -eq 0 ] || exit 1
    echo "check-mediaremote-adapter: UPSTREAM matches $repository $tag ($commit)."
fi

echo "check-mediaremote-adapter: the vendored adapter matches its pin."
