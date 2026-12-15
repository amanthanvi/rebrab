#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
export fixture
mkdir -p "$fixture/bin" "$fixture/temp"

# A fake LaunchServices waiter never observes its app exiting. The runner must
# still report its deadline. Neither pgrep nor open operates on a real app.
mkdir "$fixture/Rebrab Dev.app"
sed -e 's@^APP="/Applications/@APP="$fixture/@' -e 's/^TIMEOUT_SECONDS=.*/TIMEOUT_SECONDS=1/' \
    "$ROOT/scripts/bench-resident.sh" > "$fixture/bench-resident.sh"
cat > "$fixture/bin/pgrep" <<'STUB'
#!/bin/sh
case "$scenario" in
    foreign-owner) printf '999999\n' ;;
    reused-pid|unacknowledged|wrong-log|acknowledged) [ -e "$fixture/launched" ] && printf '999999\n' ;;
    *) exit 1 ;;
esac
STUB
cat > "$fixture/bin/ps" <<'STUB'
#!/bin/sh
if [ "$2" = -p ] && [ "$3" = 999999 ]; then
    [ ! -f "$fixture/quit-request" ] || exit 1
    started='Wed Dec  2 23:00:00 2026'
    owner=$(/usr/bin/id -u)
    case "$scenario" in
        foreign-owner) owner=$((owner + 1)) ;;
        reused-pid)
            hits=0
            [ ! -f "$fixture/identity-reads" ] || read -r hits < "$fixture/identity-reads"
            printf '%s\n' "$((hits + 1))" > "$fixture/identity-reads"
            [ "$hits" -lt 1 ] || started='Wed Dec  2 23:00:01 2026'
            ;;
    esac
    printf '%s %s %s\n' "$started" "$owner" "$fixture/Rebrab Dev.app/Contents/MacOS/Rebrab Dev"
else
    exec /bin/ps "$@"
fi
STUB
cat > "$fixture/bin/open" <<'STUB'
#!/bin/sh
touch "$fixture/launched"
if [ "$scenario" = foreign-owner ]; then
    printf 'RESIDENT PASS\n' > "$6"
    exit 0
fi
if [ "$#" -ge 10 ]; then
    case "$scenario" in
        reused-pid|wrong-log|acknowledged) printf 'RESIDENT START %s 999999\n' "${10}" > "$6" ;;
        unacknowledged) printf 'RESIDENT START unrelated 999999\n' > "$6" ;;
    esac
fi
exec /bin/sleep 5
STUB
cat > "$fixture/bin/osascript" <<'STUB'
#!/bin/sh
case "$*" in
    *runningApplicationWithProcessIdentifier\(999999\)*) touch "$fixture/quit-request" ;;
    *) touch "$fixture/unexpected-quit" ;;
esac
STUB
cat > "$fixture/bin/lsof" <<'STUB'
#!/bin/sh
[ "$scenario" != wrong-log ] || exit 1
printf '999999\n'
STUB
chmod +x "$fixture/bin/pgrep" "$fixture/bin/ps" "$fixture/bin/open" "$fixture/bin/osascript" "$fixture/bin/lsof"
export PATH="$fixture/bin:$PATH"
export TMPDIR="$fixture/temp"

scenario=foreign-owner bash "$fixture/bench-resident.sh" > "$fixture/resident.log" 2>&1 || {
    echo 'resident benchmark: a different owner’s process matched the fixture' >&2
    exit 1
}
rm "$fixture/launched"

timeout_case() {
    local scenario=$1 status=0 started=$SECONDS retained
    rm -f "$fixture/launched" "$fixture/identity-reads" "$fixture/quit-request" "$fixture/unexpected-quit"
    scenario="$scenario" bash "$fixture/bench-resident.sh" > "$fixture/resident.log" 2>&1 || status=$?
    [[ "$status" -eq 1 && "$SECONDS" -lt "$((started + 5))" ]] &&
        grep -q 'the benchmark exceeded 1 seconds' "$fixture/resident.log" || {
        echo 'resident benchmark: the LaunchServices wait exceeded the deadline' >&2
        exit 1
    }
    [[ ! -f "$fixture/unexpected-quit" ]]
    retained=$(sed -n 's/^Benchmark log retained at //p' "$fixture/resident.log")
    [[ -n "$retained" && -f "$retained" ]] || {
        echo 'resident benchmark: the failure log was lost' >&2
        exit 1
    }
}

timeout_case unacknowledged
[[ ! -e "$fixture/quit-request" ]] && grep -q 'It may still be running' "$fixture/resident.log" || {
    echo 'resident benchmark: the unrelated process was signalled or its diagnostic was absent' >&2
    exit 1
}

timeout_case reused-pid
[[ -f "$fixture/identity-reads" && ! -f "$fixture/quit-request" ]] || {
    echo 'resident benchmark: a process with a reused PID received a quit request' >&2
    exit 1
}

timeout_case wrong-log
[[ ! -f "$fixture/quit-request" ]] || {
    echo 'resident benchmark: a process without the launch log received a quit request' >&2
    exit 1
}

timeout_case acknowledged
[[ -f "$fixture/quit-request" ]] || {
    echo 'resident benchmark: the acknowledged process received no quit request' >&2
    exit 1
}

echo 'development scripts: scratch ownership and resident timeout fixtures passed'
