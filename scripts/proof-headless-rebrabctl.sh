#!/bin/sh
# Check for a console-session refusal during a headless rebrabctl request.
#
# It runs `rebrabctl authorize` from a LaunchAgent bootstrapped into the user's launchd domain (`user/<uid>`),
# which has no GUI login session, and checks for the app's refusal token. It raises no approval
# dialog, because a request from a session other than the console's is refused before any dialog (#158), and it
# changes no setting. The agent is removed afterwards.
#
# Needs: a signed Rebrab running (release or .dev), run as the same user. Two commands:
#   swift build --package-path packages/ThawCtl --product rebrabctl
#   sh scripts/proof-headless-rebrabctl.sh packages/ThawCtl/.build/debug/rebrabctl
#
# `--dry-run` as the second argument writes and prints the agent's plist and stops before touching launchd.
set -eu

ctl=${1:?usage: sh scripts/proof-headless-rebrabctl.sh <path to rebrabctl> [--dry-run]}
dry=${2:-}
[ -x "$ctl" ] || { echo "not an executable: $ctl" >&2; exit 2; }
ctl=$(cd "$(dirname "$ctl")" && pwd)/$(basename "$ctl")

uid=$(id -u)
label=com.amanthanvi.rebrab.proof-headless.$$
dir=$(mktemp -d "${TMPDIR:-/tmp}/rebrab-proof-headless.XXXXXX")
plist=$dir/$label.plist
out=$dir/agent.out
logfile=$dir/rebrab.log
logpid=

cleanup() {
    [ -n "$logpid" ] && kill "$logpid" 2>/dev/null || true
    launchctl bootout "user/$uid/$label" >/dev/null 2>&1 || true
    rm -rf "$dir"
}
trap cleanup EXIT INT TERM

cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$label</string>
    <key>ProgramArguments</key><array><string>$ctl</string><string>authorize</string></array>
    <key>RunAtLoad</key><true/>
    <key>StandardOutPath</key><string>$out</string>
    <key>StandardErrorPath</key><string>$out</string>
</dict>
</plist>
EOF
plutil -lint "$plist" >/dev/null

if [ "$dry" = "--dry-run" ]; then
    echo "agent plist ($plist):"
    cat "$plist"
    echo "would run: launchctl bootstrap user/$uid $plist"
    exit 0
fi

pgrep -f "/Contents/MacOS/Rebrab" >/dev/null 2>&1 || { echo "Rebrab is not running: start the signed build first." >&2; exit 2; }

# Only ordinary approval refusals have this category. The diagnostic message body stays private.
log stream --level info --style compact --predicate 'subsystem IN {"com.amanthanvi.rebrab", "com.amanthanvi.rebrab.dev"} AND category == "SettingsURIApproval"' > "$logfile" 2>&1 &
logpid=$!
sleep 2

launchctl bootstrap "user/$uid" "$plist"
sleep 8
launchctl bootout "user/$uid/$label" >/dev/null 2>&1 || true
sleep 1
kill "$logpid" 2>/dev/null || true
logpid=

if grep -q "not running" "$out" 2>/dev/null; then
    echo "FAIL: rebrabctl's own lookup did not find the running build from this session."
    exit 1
elif grep -Fq "Settings URI: approval refused reason=not-console-session" "$logfile" 2>/dev/null; then
    echo "PASS: observed an approval refusal at the console-session check. The log does not identify the sender."
elif grep -Fq "Settings URI: approval refused reason=" "$logfile" 2>/dev/null; then
    echo "FAIL: Rebrab refused approval for another reason."
    exit 1
else
    echo "INCONCLUSIVE: no approval refusal was observed. Check that Settings URI is enabled and this session can read Rebrab's log."
    exit 2
fi
