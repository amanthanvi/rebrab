#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
cd "$fixture"
mkdir -p scripts docs bin
cp "$ROOT/LICENSE" .
cp "$ROOT/scripts/check-license.sh" scripts/
git init -q
git add LICENSE scripts/

name="Platform""RuntimeKit"
printf '%s\n' "$name" > "docs/$name"
git add docs/
bash scripts/check-license.sh > output 2>&1

real_git=$(command -v git)
export real_git
cat > bin/git <<'STUB'
#!/usr/bin/env bash
case "$1:$PROBE" in
    ls-files:long)
        if [[ "$2" == -z ]]; then /bin/cat paths; else tr '\000' '\n' < paths; fi ;;
    ls-files:list-error) exit 128 ;;
    grep:grep-error) exit 128 ;;
    *) exec "$real_git" "$@" ;;
esac
STUB
chmod +x bin/git

rejects() {
    local probe=$1 diagnostic=$2 status=0
    PATH="$fixture/bin:$PATH" PROBE="$probe" bash scripts/check-license.sh > output 2>&1 || status=$?
    [[ "$status" -eq 1 ]] && grep -Fq "$diagnostic" output || {
        printf 'FAIL %s: expected status 1 and diagnostic %s, got %s\n' "$probe" "$diagnostic" "$status" >&2
        exit 1
    }
}

rejects grep-error 'git grep failed'
rejects list-error 'git ls-files failed'

if [[ "$(id -u)" -ne 0 ]]; then
    printf '%s\n' "$name" > unreadable
    git add unreadable
    chmod 000 unreadable
    grep_rc=0
    git grep -l -F -e "$name" -- unreadable > /dev/null 2> actual-git-error || grep_rc=$?
    [[ "$grep_rc" -ne 0 && -s actual-git-error ]]
    rejects real 'git grep failed'
    chmod 600 unreadable
    git rm -f unreadable >/dev/null
fi

# An early hit followed by much more than a pipe buffer. The mock also serves a
# newline-delimited list to exercise the original producer/grep pipeline.
printf 'A%s\0' "$name" > paths
for ((i=1; i<=8192; i++)); do printf 'z%05d-%080d\0' "$i" 0; done >> paths
rejects long 'a tracked path outside docs/ contains'

named_path="$name"$'\n'" with newline"
touch "$named_path"
git add -- "$named_path"
rejects real 'a tracked path outside docs/ contains'

printf '%s\n' "$name" > tracked-text
git add tracked-text
rejects real 'appears outside docs/'
echo 'license gate: all fixtures passed'
