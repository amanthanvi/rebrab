#!/usr/bin/env bash
# The paired WindowServer runner's help, its dry run (which must touch nothing) and its arithmetic.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SCRIPT="$ROOT/scripts/bench/windowserver-paired.py"

python3 -I "$SCRIPT" --help | grep -q "Usage:" || { echo "no usage in --help" >&2; exit 1; }

TEMP_DIR=$(mktemp -d)
trap 'rm -rf "$TEMP_DIR"' EXIT
mkdir -p "$TEMP_DIR/build" "$TEMP_DIR/out" "$TEMP_DIR/Fake.app"
status=0
output=$(python3 -I "$SCRIPT" "$TEMP_DIR/Fake.app" dry --dry-run --build-dir "$TEMP_DIR/build" \
    --out "$TEMP_DIR/out" --domain com.example.unused) || status=$?
[[ $status -eq 2 ]] || { echo "dry run on a non-Rebrab bundle exited $status, not 2" >&2; exit 1; }
[[ "$output" == *"isn't a Rebrab app bundle"* ]] || { echo "dry run didn't name the bundle problem" >&2; exit 1; }
[[ "$output" == *"xcodebuild lane: free"* ]] || { echo "dry run didn't report the lanes" >&2; exit 1; }
[[ "$output" == *"exact pid through NSRunningApplication terminate, SIGTERM only after 10 s"* ]] || { echo "dry run didn't state the graceful quit" >&2; exit 1; }
[[ -z "$(find "$TEMP_DIR/build" "$TEMP_DIR/out" -mindepth 1)" ]] || { echo "dry run wrote files" >&2; exit 1; }

python3 -I - "$SCRIPT" <<'PY'
import importlib.util, io, math, plistlib, signal, subprocess, sys, tempfile
from contextlib import redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("paired", sys.argv[1])
paired = importlib.util.module_from_spec(spec)
spec.loader.exec_module(paired)

assert paired.parse_cpu_time("1:02.50") == 62.5
assert paired.parse_cpu_time("2:00:01.00") == 7201.0
assert paired.parse_cpu_time("1-00:00:00.00") == 86400.0
assert paired.first_even_minute(0.0) == 0.0
assert paired.first_even_minute(1.0) == 120.0
assert paired.first_even_minute(61.0) == 120.0
assert paired.first_even_minute(121.0) == 240.0
assert paired.idle_needed(1000.0, 1119.5) == 419
assert paired.t95(9) == 2.262 and paired.t95(22) == 2.086 and paired.t95(500) == 1.980

# (c)'s ten cycles from BENCHMARKS.md: mean 1.712, sd 0.666, 95% CI 1.24 to 2.19.
s = paired.summarize([1.670, 1.490, 2.753, 1.394, 1.673, 1.668, 1.743, 2.826, 0.529, 1.378])
assert s["n"] == 10
assert math.isclose(s["mean"], 1.7124, abs_tol=1e-4)
assert math.isclose(s["sd"], 0.666, abs_tol=1e-3)
assert math.isclose(s["ci_low"], 1.236, abs_tol=1e-3) and math.isclose(s["ci_high"], 2.189, abs_tol=1e-3)

with tempfile.TemporaryDirectory() as directory:
    base = Path(directory)
    build, results = base / "build", base / "results"
    build.mkdir()
    app = base / "Fake.app"
    args = SimpleNamespace(build_dir=build, app=app, domain="com.example.unused", task="test", label="retry", max_minutes=1)
    session = paired.Session(args, results / args.label, print)

    # Cancellation during the confirmation delay still owns the file created by O_EXCL.
    with patch.object(paired.time, "sleep", side_effect=KeyboardInterrupt):
        try:
            session.take_lock()
        except KeyboardInterrupt:
            assert session.close()
    assert not session.lock.exists(), "interrupted acquisition stranded the session lock"

    with patch.object(paired.time, "sleep"):
        assert session.take_lock()
    replacement = build / "replacement"
    replacement.write_text("someone else's session")
    replacement.replace(session.lock)
    assert session.close() and session.lock.read_text() == "someone else's session"
    session.lock.unlink()

    session.prepare_output()
    other = paired.Session(args, session.out, print)
    try:
        other.prepare_output()
    except FileExistsError:
        assert other.close()
    else:
        raise AssertionError("two independent sessions claimed the same output")
    assert session.close()
    other.prepare_output()  # An empty retry is allowed after release.
    assert other.close()
    session.backup.write_bytes(b"keep recovery data")
    try:
        session.prepare_output()
    except FileExistsError:
        assert session.backup.read_bytes() == b"keep recovery data"
    else:
        raise AssertionError("a nonempty retry would overwrite the previous export")
    finally:
        assert session.close()

    binary = app / "Contents/MacOS/Rebrab"
    binary.parent.mkdir(parents=True)
    binary.touch()
    argv = [sys.argv[0], str(app), args.label, "--out", str(results), "--build-dir", str(build)]
    with patch.object(sys, "argv", argv), patch.object(paired, "pids_named", return_value=[]), \
            patch.object(paired, "hid_idle", return_value=1000), patch.object(paired, "screen_locked", return_value=False), \
            patch.object(paired.Lane, "acquire", side_effect=AssertionError("a reused label waited for a lane")):
        assert paired.main() == 2

    with patch.object(sys, "argv", [sys.argv[0], str(app), "../escape", "--out", str(results)]):
        try:
            paired.main()
        except SystemExit as error:
            assert error.code == 2
        else:
            raise AssertionError("a label with a path component was accepted")

    # A failed per-key deletion still imports the backup and verifies the result.
    recovered = paired.Session(args, results / "delete-failure", print)
    recovered.prepare_output()
    recovered.backup.write_bytes(plistlib.dumps({"before": True}))
    recovered.exported = True
    operations = []

    def previous_values(command, **kwargs):
        operation = command[1]
        operations.append(operation)
        if operation == "export":
            path = Path(command[-1])
            value = {"before": False, "transient": True} if path.name == "defaults-after.plist" else {"before": True}
            path.write_bytes(plistlib.dumps(value))
        if operation == "delete":
            if kwargs.get("check"):
                raise subprocess.CalledProcessError(1, command)
            return subprocess.CompletedProcess(command, 1)
        return subprocess.CompletedProcess(command, 0)

    with patch.object(paired.subprocess, "run", side_effect=previous_values):
        assert recovered.close()
    assert operations == ["export", "delete", "import", "export"], operations

    # Fail a post-run preferences export while holding the session and both lanes.
    restore_output = results / "restore"
    def defaults(command, **kwargs):
        path = Path(command[-1])
        if path.name == "defaults-backup.plist":
            path.write_bytes(plistlib.dumps({"before": True}))
            return subprocess.CompletedProcess(command, 0)
        if kwargs.get("check"):
            raise subprocess.CalledProcessError(1, command)
        return subprocess.CompletedProcess(command, 1)

    previous_handlers = {signum: signal.getsignal(signum) for signum in paired.STOP_SIGNALS}
    argv = [sys.argv[0], str(app), "restore", "--out", str(results), "--build-dir", str(build)]
    try:
        with patch.object(sys, "argv", argv), patch.object(paired, "preflight", return_value=(0, [])), \
                patch.object(paired.time, "sleep"), patch.object(paired.Session, "launch", return_value=True), \
                patch.object(paired, "measure", return_value=0), patch.object(paired.subprocess, "run", side_effect=defaults):
            try:
                paired.main()
            except SystemExit as error:
                assert error.code == 6
            else:
                raise AssertionError("a failed restore must report exit 6")
    finally:
        for signum, handler in previous_handlers.items():
            signal.signal(signum, handler)
    assert not list(build.iterdir()), "restore failure stranded the session or a build lane"
    assert plistlib.loads((restore_output / "defaults-backup.plist").read_bytes()) == {"before": True}
    previous_handlers = {signum: signal.getsignal(signum) for signum in paired.STOP_SIGNALS}
    output = io.StringIO()
    argv = [sys.argv[0], str(app), "no-export", "--out", str(results), "--build-dir", str(build)]
    try:
        with redirect_stdout(output), patch.object(sys, "argv", argv), \
                patch.object(paired, "preflight", return_value=(0, [])), \
                patch.object(paired.Session, "take_lock", return_value=True), \
                patch.object(paired.Session, "prepare_output"), \
                patch.object(paired.Session, "export_defaults", return_value=False), \
                patch.object(paired.Session, "close", return_value=False):
            try:
                paired.main()
            except SystemExit as error:
                assert error.code == 6
            else:
                raise AssertionError("the cleanup failure must report exit 6")
    finally:
        for signum, handler in previous_handlers.items():
            signal.signal(signum, handler)
    assert "weren't restored exactly" in output.getvalue()
    assert "defaults-backup.plist" not in output.getvalue(), "promised a missing recovery export"
PY
echo "windowserver-paired: ok"
