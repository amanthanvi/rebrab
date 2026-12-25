#!/usr/bin/env bash
# Tests scripts/build-lock.sh in a scratch folder: one job at a time per lane, in order, however jobs end.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export BUILD_LOCK_ROOT="$scratch" BUILD_LOCK_POLL=0.05
lock() { sh "$ROOT/scripts/build-lock.sh" "$@"; }
fail() { echo "test-build-lock: $*" >&2; exit 1; }
tickets() { find "$scratch/xcodebuild.lock.d.queue" -type f | wc -l | tr -d ' '; }
wait_for() { for _ in $(seq 200); do if eval "$1"; then return; fi; sleep 0.05; done; fail "timed out waiting for: $1"; }

# The command's own status comes back, and the lock is gone afterwards.
status=0; lock sh -c 'exit 7' || status=$?
[[ $status == 7 && ! -e $scratch/xcodebuild.lock.d ]] || fail "exit status $status, or the lock stayed"

# Jobs in one lane never overlap: each fails if it finds another's marker.
job='mkdir "$0/busy" || { echo overlap >> "$0/overlaps"; exit 1; }; sleep 0.1; rmdir "$0/busy"; echo done >> "$0/done"'
pids=()
for _ in 1 2 3 4 5 6; do lock sh -c "$job" "$scratch" 2>/dev/null & pids+=($!); done
for pid in "${pids[@]}"; do wait "$pid" || fail "a job overlapped another"; done
[[ ! -e $scratch/overlaps && $(wc -l < "$scratch/done") -eq 6 ]] || fail "not all six jobs ran alone"

# While one job holds the lane: a compile gate goes ahead of an ordinary waiter, and the packages lane is free.
lock sh -c 'until [ -e "$0/go" ]; do sleep 0.05; done' "$scratch" & holder=$!
wait_for '[[ -e $scratch/xcodebuild.lock.d/owner ]]'
lock sh -c 'echo ordinary >> "$0/order"' "$scratch" 2>/dev/null & first=$!
wait_for '[[ $(tickets) == 1 ]]'
BUILD_LOCK_PRIORITY=compile lock sh -c 'echo gate >> "$0/order"' "$scratch" 2>/dev/null & second=$!
wait_for '[[ $(tickets) == 2 ]]'
BUILD_LOCK_LANE=packages lock true || fail "the packages lane waited for the xcodebuild lane"
touch "$scratch/go"
wait "$holder" "$first" "$second"
[[ $(tr '\n' ' ' < "$scratch/order") == "gate ordinary " ]] || fail "order: $(cat "$scratch/order")"

# A lock and tickets left by processes that are gone don't block anyone, and of several waiters one takes over. The
# second ticket's process ID now belongs to another process: this one.
sh -c 'exit 0' & dead=$!; wait "$dead"
queue=$scratch/xcodebuild.lock.d.queue
for _ in 1 2 3; do
    mkdir "$scratch/xcodebuild.lock.d"; echo "$dead then dead" > "$scratch/xcodebuild.lock.d/owner"
    echo dead > "$queue/00000000000000.$dead"
    printf '%s\n' "$$ reused" "Thu Jan  1 00:00:00 1970" > "$queue/00000000000001.$$"
    rm -f "$scratch/done"; pids=()
    for priority in "" compile "" compile; do
        BUILD_LOCK_PRIORITY=$priority lock sh -c "$job" "$scratch" 2>/dev/null & pids+=($!)
    done
    for pid in "${pids[@]}"; do wait "$pid" || fail "a job overlapped another after a takeover"; done
    [[ $(wc -l < "$scratch/done") -eq 4 && $(tickets) == 0 ]] || fail "the dead holder's lock was not taken over"
done

# A lock whose owner was never written is taken over once it is a minute old, and not before.
mkdir "$scratch/xcodebuild.lock.d"
lock touch "$scratch/after-ownerless" 2>/dev/null & waiter=$!
sleep 0.5
[[ ! -e $scratch/after-ownerless ]] || fail "a lock being taken was removed"
touch -t 202001010000 "$scratch/xcodebuild.lock.d"
wait "$waiter" && [[ -e $scratch/after-ownerless ]] || fail "a lock without an owner blocked the lane"

# A wrapper killed outright leaves its job running, and the next one waits for that job.
sh "$ROOT/scripts/build-lock.sh" sh -c 'until [ -e "$0/finish" ]; do sleep 0.05; done; touch "$0/finished"' "$scratch" & holder=$!
wait_for '[[ -s $scratch/xcodebuild.lock.d/job ]]'
kill -9 "$holder"; wait "$holder" 2>/dev/null || true
lock test -e "$scratch/finished" 2>/dev/null & waiter=$!
sleep 0.5
touch "$scratch/finish"
wait "$waiter" || fail "a job started while a killed wrapper's job still ran"

# A job inside a hold runs in it rather than waiting for itself, and a waiter whose ticket was cleaned away still runs.
lock sh "$ROOT/scripts/build-lock.sh" touch "$scratch/nested" & nested=$!
wait_for '[[ -e $scratch/nested ]]'; wait "$nested"
rm -f "$scratch/go"
lock sh -c 'until [ -e "$0/go" ]; do sleep 0.05; done' "$scratch" & holder=$!
wait_for '[[ -e $scratch/xcodebuild.lock.d/owner ]]'
lock true 2>/dev/null & waiter=$!
wait_for '[[ $(tickets) == 1 ]]'
rm -rf "$queue"; touch "$scratch/go"
wait "$holder" "$waiter" || fail "a waiter without a ticket never ran"

# The locks belong to the script's repository, not the folder it is run from.
elsewhere=$(mktemp -d "$scratch/elsewhere.XXXX")
git init -q "$elsewhere/other"; mkdir -p "$elsewhere/repo/scripts" "$elsewhere/plain"
git init -q "$elsewhere/repo"; cp "$ROOT/scripts/build-lock.sh" "$elsewhere/repo/scripts/"
for from in other plain; do
    (cd "$elsewhere/$from" && env -u BUILD_LOCK_ROOT sh ../repo/scripts/build-lock.sh test -d ../repo/.build/xcodebuild.lock.d) ||
        fail "run from $from, the lock was not in the script's repository"
done

# A job stopped while it waits leaves no ticket.
lock sleep 1 & holder=$!
wait_for '[[ -e $scratch/xcodebuild.lock.d/owner ]]'
sh "$ROOT/scripts/build-lock.sh" true 2>/dev/null & waiter=$!
wait_for '[[ $(tickets) == 1 ]]'
kill "$waiter"; wait "$waiter" 2>/dev/null || true
[[ $(tickets) == 0 ]] || fail "a stopped waiter left its ticket"
wait "$holder"

status=0; BUILD_LOCK_LANE=other lock true 2>/dev/null || status=$?
[[ $status == 2 ]] || fail "an unknown lane was accepted"
echo "build-lock tests passed"
