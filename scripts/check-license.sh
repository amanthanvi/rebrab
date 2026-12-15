#!/usr/bin/env bash
# Fails when Rebrab's license file is not the GNU GPL v3 text, or when a tracked file
# outside docs/ names Thaw's closed runtime component or its license exception.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${root}"

fail() {
  printf 'check-license: %s\n' "$*" >&2
  exit 1
}

[[ -s LICENSE ]] || fail "LICENSE is missing or empty"
grep -q '^[[:space:]]*GNU GENERAL PUBLIC LICENSE[[:space:]]*$' LICENSE \
  || fail "LICENSE is not the GNU General Public License"
grep -q '^[[:space:]]*Version 3, 29 June 2007[[:space:]]*$' LICENSE \
  || fail "LICENSE is not version 3 of the GNU General Public License"
grep -q '^[[:space:]]*TERMS AND CONDITIONS[[:space:]]*$' LICENSE \
  || fail "LICENSE is missing the GPL-3.0 terms and conditions"
if grep -q 'LESSER GENERAL PUBLIC LICENSE\|AFFERO GENERAL PUBLIC LICENSE' LICENSE; then
  fail "LICENSE is the LGPL or AGPL, not the GPL"
fi

# The names are assembled from parts so this script does not match itself.
forbidden=(
  "prk""-bin"
  "Platform""RuntimeKit"
  "LICENSE""-EXCEPTION"
)

scratch=$(mktemp -d) || fail "could not create temporary scan directory"
trap 'rm -rf -- "$scratch"' EXIT
paths="$scratch/paths"
diagnostics="$scratch/diagnostics"
git ls-files -z -- . ':(exclude)docs/' > "$paths" || fail "git ls-files failed"

status=0
for name in "${forbidden[@]}"; do
  grep_status=0
  matches="$(git grep -l -F -e "${name}" -- . ':(exclude)docs/' 2> "$diagnostics")" || grep_status=$?
  # Git can return 1 after a read error as well as when it finds no matches.
  if [[ -s "$diagnostics" || "$grep_status" -gt 1 ]]; then
    fail "git grep failed"
  fi
  if [[ "$grep_status" -eq 0 ]]; then
    printf 'check-license: "%s" appears outside docs/ in:\n%s\n' "${name}" "${matches}" >&2
    status=1
  fi
done
while IFS= read -r -d '' path; do
  for name in "${forbidden[@]}"; do
    if [[ "$path" == *"$name"* ]]; then
      printf 'check-license: a tracked path outside docs/ contains "%s"\n' "$name" >&2
      status=1
      break
    fi
  done
done < "$paths"
((status == 0)) || exit 1

printf 'check-license: LICENSE is GPL-3.0 and no closed-component references remain outside docs/.\n'
