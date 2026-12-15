#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
TEMP_DIR=$(mktemp -d)
trap 'rm -rf "$TEMP_DIR"' EXIT
mkdir -p "$TEMP_DIR/checkout with spaces/scripts" "$TEMP_DIR/bin"
SCRIPT="$TEMP_DIR/checkout with spaces/scripts/devrun.sh"
# Keep filesystem operations real, but aim them entirely at the fixture.
sed 's@^DEST="/Applications/@DEST="$TEST_STATE/Applications/@' "$ROOT/scripts/devrun.sh" > "$SCRIPT"

real_python=$(command -v python3)
export real_python

# All commands that could touch the installed app are replaced inside the fixture.
cat > "$TEMP_DIR/bin/fake-command" <<'STUB'
#!/usr/bin/env bash
set -eu
name=${0##*/}
printf '%s %s\n' "$name" "$*" >> "$TEST_STATE/commands"
case "$name" in
    xcodebuild)
        [[ " $* " == *' -scmProvider system '* && " $* " == *' -packageAuthorizationProvider netrc '* &&
            " $* " == *' -onlyUsePackageVersionsFromResolvedFile '* ]] || exit 97
        case " $* " in
            *' -resolvePackageDependencies '*)
                echo 'RAW: package resolution'
                [[ "$SCENARIO" != resolve-failure ]] || { echo 'error: package resolution failed'; exit 67; }
                ;;
            *' -showBuildSettings '*)
                [[ "$SCENARIO" != settings-failure ]] || { echo 'error: build settings unavailable'; exit 68; }
                echo '    PRIVATE_BUILD_SETTING = fixture-value'
                printf '    BUILT_PRODUCTS_DIR = %s\n' "$TEST_STATE/products"
                ;;
            *' build '*)
                [[ " $* " == *' -hideShellScriptEnvironment '* ]] || exit 97
                echo 'RAW: compiler output'
                if [[ "$SCENARIO" == signing-* && "$*" != *'CODE_SIGN_IDENTITY=-'* ]]; then
                    echo 'error: No signing certificate "Mac Development" found'
                    exit 65
                fi
                if [[ "$SCENARIO" == signing-retry-failure ]]; then
                    echo 'example.swift:9: error: local build failed'
                    exit 66
                fi
                if [[ "$SCENARIO" == build-failure ]]; then
                    echo 'example.swift:7: error: missing argument'
                    # Put the diagnostic beyond a simple last-N-lines fallback.
                    for _ in {1..80}; do echo 'compiler detail'; done
                    exit 65
                fi
                ;;
        esac
        ;;
    pgrep)
        if [[ "$SCENARIO" == lookup-error ]]; then exit 3; fi
        if [[ "$SCENARIO" == multiple-copies ]]; then printf '4111\n4112\n'; exit 0; fi
        if [[ -f "$TEST_STATE/launched" && "$SCENARIO" != launch-timeout ]]; then
            echo 4242
        elif {
            [[ "$SCENARIO" == stop-* || "$SCENARIO" == foreign-* || "$SCENARIO" == reused-pid ]] ||
                [[ "$SCENARIO" == started-during-stage && -f "$TEST_STATE/started-during-stage" ]]
        } && [[ ! -f "$TEST_STATE/stopped" ]]; then
            echo 4111
        else
            exit 1
        fi
        ;;
    ps)
        [[ "$1" == -ww && "$2" == -p && ( "$3" == 4111 || "$3" == 4242 ) ]] || exit 98
        owner=$UID
        executable="$TEST_STATE/Applications/Rebrab Dev.app/Contents/MacOS/Rebrab Dev"
        started='Wed Dec  2 23:00:00 2026'
        case "$SCENARIO" in
            foreign-owner) owner=$((UID + 1)) ;;
            foreign-path) executable="$TEST_STATE/other/Rebrab Dev" ;;
            reused-pid)
                if [[ -e "$TEST_STATE/checked" ]]; then started='Wed Dec  2 23:00:01 2026'; fi
                touch "$TEST_STATE/checked"
                ;;
        esac
        printf '%s %s %s\n' "$started" "$owner" "$executable"
        ;;
    open)
        if [[ "$SCENARIO" == started-during-stage ]]; then
            [[ -f "$TEST_STATE/stopped" && -d "$1.install.lock" ]] || exit 98
        fi
        [[ "$SCENARIO" != open-failure ]] || { echo 'error: launch request rejected'; exit 70; }
        touch "$TEST_STATE/launched"
        ;;
    defaults)
        case "$SCENARIO" in
            logging-on) echo 1 ;;
            logging-off) echo 0 ;;
            logging-unknown) echo unexpected ;;
            logging-unreadable) echo 'Failed to read preferences' >&2; exit 1 ;;
            *) echo 'The domain/default pair does not exist' >&2; exit 1 ;;
        esac
        ;;
    tee)
        /usr/bin/tee "$@"
        [[ "$SCENARIO" != log-failure ]] || exit 74
        ;;
    ditto)
        if [[ "$SCENARIO" == staging-failure ]]; then echo 'ditto: no space left' >&2; exit 71; fi
        /bin/cp -R "$@"
        if [[ "$SCENARIO" == started-during-stage ]]; then touch "$TEST_STATE/started-during-stage"; fi
        ;;
    mv|python3)
        if [[ "$name" == python3 ]]; then
            [[ "$1" == -I && "$2" == - ]] || exit 99
            source=$3 destination=$4
        else
            source=$1 destination=$2
        fi
        case "$SCENARIO:$source" in
            swap-collision:*/replacement.app|rollback-collision:*/previous.app)
                /bin/mkdir "$destination"
                touch "$destination/collision-marker"
                ;;
            install-failure:*/replacement.app|rollback-failure:*/replacement.app|rollback-failure:*/previous.app|rollback-collision:*/replacement.app)
                echo 'rename: Permission denied' >&2
                exit 69
                ;;
        esac
        if [[ "$name" == python3 ]]; then exec "$real_python" "$@"; fi
        /bin/mv "$@"
        ;;
    sleep) /bin/sleep 0.01 ;;
    osascript)
        [[ "$1" == -l && "$2" == JavaScript && "$3" == - && "$4" == 4111 &&
            "$5" == com.amanthanvi.rebrab.dev && "$6" == "$TEST_STATE/Applications/Rebrab Dev.app" &&
            "$7" == "$6/Contents/MacOS/Rebrab Dev" ]] || exit 98
        cat > "$TEST_STATE/quit-script"
        [[ "$SCENARIO" != stop-refused ]] || exit 1
        if [[ "$SCENARIO" == stop-existing || "$SCENARIO" == started-during-stage ]]; then touch "$TEST_STATE/stopped"; fi
        ;;
    pkill) exit 98 ;;
    *) echo "Unexpected command: $name" >&2; exit 99 ;;
esac
STUB
chmod +x "$TEMP_DIR/bin/fake-command"
for command in xcodebuild pgrep ps open defaults ditto mv python3 sleep osascript pkill tee; do
    ln -s fake-command "$TEMP_DIR/bin/$command"
done

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
contains() { grep -Fq -- "$2" "$1" || fail "Missing '$2' in $1"; }
excludes() { if grep -Fq -- "$2" "$1"; then fail "Unexpected '$2' in $1"; fi; }
once() { [[ $(grep -Fc -- "$2" "$1") -eq 1 ]] || fail "Expected '$2' once in $1"; }

make_bundle() {
    mkdir -p "$1/Contents"
    printf '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string></dict></plist>\n' \
        "$2" > "$1/Contents/Info.plist"
}

run_case() {
    local expected=$1 actual=0
    shift
    TEST_STATE="$TEMP_DIR/$SCENARIO-$RANDOM"
    mkdir -p "$TEST_STATE/tmp" "$TEST_STATE/Applications"
    DEST="$TEST_STATE/Applications/Rebrab Dev.app"
    if [[ "$SCENARIO" != missing-product ]]; then
        make_bundle "$TEST_STATE/products/Rebrab Dev.app" com.amanthanvi.rebrab.dev
    fi
    case "$SCENARIO" in
        staging-failure|install-failure|rollback-failure|replace-existing|started-during-stage|swap-collision|rollback-collision|\
        stop-*|foreign-*|multiple-copies|reused-pid|lookup-error)
            make_bundle "$DEST" com.amanthanvi.rebrab.dev
            touch "$DEST/previous-marker"
            ;;
        wrong-destination)
            make_bundle "$DEST" com.example.other
            touch "$DEST/previous-marker"
            ;;
        symlink-destination) ln -s "$TEST_STATE/nonexistent" "$DEST" ;;
        locked-destination) mkdir "$DEST.install.lock" ;;
    esac
    : > "$TEST_STATE/commands"
    env PATH="$TEMP_DIR/bin:$PATH" TMPDIR="$TEST_STATE/tmp/" SCENARIO="$SCENARIO" TEST_STATE="$TEST_STATE" \
        /bin/bash "$SCRIPT" "$@" > "$TEST_STATE/output" 2> "$TEST_STATE/stderr" || actual=$?
    cat "$TEST_STATE/stderr" >> "$TEST_STATE/output"
    [[ "$actual" -eq "$expected" ]] || fail "$SCENARIO: expected exit $expected, got $actual"
    OUTPUT="$TEST_STATE/output"
    COMMANDS="$TEST_STATE/commands"
    LOG=$(awk '/^Log: / { sub(/^Log: /, ""); print; exit }' "$OUTPUT")
    [[ -f "$LOG" ]] || fail "$SCENARIO: no readable log path"
    [[ "$LOG" == "$TEST_STATE/tmp/"* ]] || fail "$SCENARIO: log is not in TMPDIR"
    [[ "$LOG" != *//* ]] || fail "$SCENARIO: duplicate slash in log path"
    excludes "$OUTPUT" $'\033'
    excludes "$OUTPUT" 'PRIVATE_BUILD_SETTING'
    excludes "$LOG" 'PRIVATE_BUILD_SETTING'
    excludes "$COMMANDS" 'pkill '
}

SCENARIO=logging-on
run_case 0
contains "$OUTPUT" 'Build...'
contains "$OUTPUT" 'Build: done ('
excludes "$OUTPUT" 'Check prerequisites'
contains "$LOG" '== Check prerequisites =='
contains "$OUTPUT" 'Stop previous app: not running.'
excludes "$OUTPUT" 'Stop previous app...'
excludes "$OUTPUT" 'Stop previous app: done'
contains "$OUTPUT" 'Running Rebrab Dev (PID 4242).'
contains "$OUTPUT" 'Diagnostic logging: on (saved setting).'
excludes "$OUTPUT" 'RAW:'
contains "$LOG" 'RAW: compiler output'
contains "$LOG" 'RAW: package resolution'
contains "$COMMANDS" '/Applications/Rebrab Dev\.app/Contents/MacOS/Rebrab Dev( |$)'

SCENARIO=logging-off
run_case 0 --debug --verbose
contains "$OUTPUT" 'RAW: compiler output'
contains "$OUTPUT" 'Check prerequisites: done ('
contains "$OUTPUT" 'Diagnostic logging: off (saved setting).'
contains "$COMMANDS" '-configuration Debug'

SCENARIO=logging-default
run_case 0 --skip-packages
contains "$OUTPUT" 'Resolve packages: skipped (--skip-packages).'
contains "$OUTPUT" 'Diagnostic logging: off (Release default).'
excludes "$COMMANDS" '-resolvePackageDependencies'
run_case 0 --debug
contains "$OUTPUT" 'Diagnostic logging: on (Debug default).'

SCENARIO=logging-unknown
run_case 0
contains "$OUTPUT" 'Diagnostic logging: unknown'
SCENARIO=logging-unreadable
run_case 0
contains "$OUTPUT" 'Diagnostic logging: unknown'
contains "$LOG" 'Failed to read preferences'

SCENARIO=stop-existing
run_case 0
contains "$COMMANDS" 'osascript '
contains "$OUTPUT" 'Stop previous app: done ('
excludes "$OUTPUT" 'force-quitting'
excludes "$COMMANDS" 'pkill '
contains "$TEST_STATE/quit-script" 'runningApplicationWithProcessIdentifier'
contains "$TEST_STATE/quit-script" 'app.bundleIdentifier'
contains "$TEST_STATE/quit-script" 'app.bundleURL.path'
contains "$TEST_STATE/quit-script" 'app.executableURL.path'
for SCENARIO in stop-timeout stop-refused multiple-copies foreign-owner foreign-path reused-pid lookup-error; do
    run_case 1
    case "$SCENARIO" in
        stop-timeout) contains "$OUTPUT" 'is still running.' ;;
        stop-refused) contains "$OUTPUT" 'Stop previous app: failed' ;;
        *) excludes "$COMMANDS" 'osascript ' ;;
    esac
    [[ -f "$DEST/previous-marker" ]] || fail 'a failed identity or quit check replaced the app'
    excludes "$COMMANDS" 'python3 -I'
    excludes "$COMMANDS" 'open '
done

SCENARIO=build-failure
run_case 65
contains "$OUTPUT" 'Build: failed'
contains "$OUTPUT" 'example.swift:7: error: missing argument'
contains "$LOG" 'compiler detail'
excludes "$COMMANDS" 'mv '
excludes "$COMMANDS" 'open '
excludes "$OUTPUT" 'Running Rebrab Dev'
run_case 65 --verbose
contains "$OUTPUT" 'RAW: compiler output'
contains "$OUTPUT" 'Build: failed'
excludes "$COMMANDS" 'mv '

excludes "$COMMANDS" 'CODE_SIGN_IDENTITY=-'

SCENARIO=signing-fallback
run_case 0
once "$OUTPUT" 'building with a local signature'
once "$LOG" 'building with a local signature'
contains "$COMMANDS" 'CODE_SIGN_IDENTITY=-'
contains "$COMMANDS" 'RUNTIME_EXCEPTION_DISABLE_LIBRARY_VALIDATION=YES'
contains "$OUTPUT" 'Running Rebrab Dev'
run_case 0 --verbose
once "$OUTPUT" 'building with a local signature'
contains "$OUTPUT" 'Running Rebrab Dev'
SCENARIO=signing-retry-failure
run_case 66
contains "$OUTPUT" 'example.swift:9: error: local build failed'
excludes "$COMMANDS" 'open '
SCENARIO=logging-default
run_case 0 --ad-hoc
contains "$COMMANDS" 'CODE_SIGN_IDENTITY=-'
excludes "$OUTPUT" 'building with a local signature'

SCENARIO=resolve-failure
run_case 67
contains "$OUTPUT" 'Resolve packages: failed'
excludes "$COMMANDS" '-configuration Release'

SCENARIO=settings-failure
run_case 68
contains "$OUTPUT" 'Build: failed'
contains "$OUTPUT" 'error: build settings unavailable'
excludes "$COMMANDS" 'mv '

SCENARIO=missing-product
run_case 1
contains "$OUTPUT" 'Build: failed'
contains "$OUTPUT" 'build product not found'
excludes "$COMMANDS" 'mv '

SCENARIO=log-failure
run_case 74 --verbose
contains "$OUTPUT" 'Check prerequisites: failed'
excludes "$COMMANDS" 'xcodebuild '

SCENARIO=wrong-destination
run_case 1
contains "$OUTPUT" 'refusing to replace'
[[ -f "$DEST/previous-marker" ]] || fail 'the foreign bundle was changed'
excludes "$COMMANDS" 'mv '
excludes "$COMMANDS" 'open '

SCENARIO=symlink-destination
run_case 1
[[ -L "$DEST" ]] || fail 'the destination symlink was changed'

SCENARIO=staging-failure
run_case 71
contains "$OUTPUT" 'Stage replacement: failed'
[[ -f "$DEST/previous-marker" ]] || fail 'the previous app was lost on staging failure'
excludes "$COMMANDS" 'mv '
excludes "$COMMANDS" 'open '

SCENARIO=locked-destination
run_case 1
contains "$OUTPUT" 'could not acquire install lock'
[[ -d "$DEST.install.lock" ]] || fail 'the other installer’s lock was removed'
excludes "$COMMANDS" 'mv '

SCENARIO=install-failure
run_case 69
contains "$OUTPUT" 'Install: failed'
contains "$OUTPUT" 'Permission denied'
[[ -f "$DEST/previous-marker" ]] || fail 'the previous app was not restored'
excludes "$COMMANDS" 'open '

SCENARIO=rollback-failure
run_case 69
contains "$OUTPUT" 'could not restore the previous app; it is saved at'
compgen -G "$DEST.install.*/previous.app/previous-marker" >/dev/null || fail 'no recovery bundle was retained'

SCENARIO=swap-collision
run_case 1
[[ -f "$DEST/collision-marker" && ! -e "$DEST/replacement.app" ]] || fail 'replacement nested in the colliding bundle'
compgen -G "$DEST.install.*/previous.app/previous-marker" >/dev/null || fail 'swap collision discarded the previous bundle'
excludes "$COMMANDS" 'open '

SCENARIO=rollback-collision
run_case 69
[[ -f "$DEST/collision-marker" && ! -e "$DEST/previous.app" ]] || fail 'rollback nested in the colliding bundle'
compgen -G "$DEST.install.*/previous.app/previous-marker" >/dev/null || fail 'rollback collision discarded the previous bundle'

SCENARIO=started-during-stage
run_case 0
contains "$COMMANDS" 'osascript '
[[ ! -e "$DEST.install.lock" ]] || fail 'install lock survived the successful launch'

SCENARIO=replace-existing
run_case 0
[[ -d "$DEST" && ! -e "$DEST/previous-marker" ]] || fail 'the previous app was not replaced'
if compgen -G "$DEST.install.*" >/dev/null; then fail 'install staging was not cleaned up'; fi

SCENARIO=open-failure
run_case 70
contains "$OUTPUT" 'Launch: failed'
excludes "$OUTPUT" 'Running Rebrab Dev'

SCENARIO=launch-timeout
run_case 1
contains "$OUTPUT" 'Launch: failed'
contains "$OUTPUT" 'no running Rebrab Dev process'
contains "$OUTPUT" 'Check Console for a crash report'
excludes "$OUTPUT" 'Running Rebrab Dev'

printf 'devrun output: all scenarios passed\n'
