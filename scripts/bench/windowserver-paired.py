#!/usr/bin/env python3
# windowserver-paired.py
# Project: Rebrab
#
# Copyright (C) 2026 Rebrab contributors
# Licensed under the GNU GPLv3
"""Measures what Now Playing's visualizer costs WindowServer, playing against paused, in one run.

See docs/BENCHMARKS.md, "S11, Now Playing's visualizer". The visualizer's Core Animation keyframes run
in the render server, so Rebrab's own counters can't see their cost: WindowServer compositing the ear
does the work. Separate runs can't resolve a cap of a couple of points while the machine's load
drifts, so this compares the two halves of each two minutes inside one run:

- the Debug build is launched with `-RebrabNowPlayingFixture alternating`, which plays in even
  wall-clock minutes and pauses in odd ones, with no audio, player or MediaRemote traffic; the
  visualizer is Bars in the ear, and Hide while paused is off, so the ear shows in both halves;
- a warm-up of at least --warmup seconds, to an even minute;
- each half reads WindowServer's CPU time (`ps -o time=` on its pid) from 5 s after the switch to
  59.5 s, and a cycle's value is playing minus paused, in points of one core;
- a cycle counts only if the idle rule held for it: no input from 300 s before the cycle to its end.
  A failed cycle is dropped and replaced, up to --replacements; one more drop stops the run;
- the summary gives n, the mean, standard deviation, minimum, maximum, median and the mean's 95%
  confidence interval (Student's t, n - 1 degrees of freedom).

The run holds both build lanes (`.build/xcodebuild.lock.d` and `.build/packages.lock.d`, as
build-lock.sh takes them) and the menu bar session lock for its whole length, so no build or test
runs beside it. It refuses to start while Bartender, Thaw or Rebrab runs, the screen is locked, or
there was input in the last 300 s (exit 3, so a caller can retry later). It exports the app's
defaults domain first, and before releasing the locks it quits the app by its exact pid, deletes
keys the run added, imports the export and checks that the domain equals it. The quit asks that
pid's NSRunningApplication to terminate, so the app takes its own quit path (restoring what it hid
and saving its state); only if it's still running 10 s later does it get SIGTERM, which is logged.

It prints only nonsecret fields: pids, CPU times, load averages and HID idle times. No command line
of any process is read or printed.

Usage:
    python3 -I scripts/bench/windowserver-paired.py <Rebrab.app> <label>
        [--cycles 10] [--replacements 3] [--warmup 120] [--out DIR] [--task NAME]
        [--build-dir DIR] [--domain ID] [--dry-run] [-- app args...]

--dry-run reports the checks and the plan and touches nothing: no lock, no lane, no defaults, no
launch. Output goes to DIR/<label> (default $TMPDIR/windowserver-paired): cycles.txt, one line per
cycle, and summary.txt.

Exit status: 0 for a finished run (even one stopped at the replacement limit, which the summary
says), 2 when it can't start (a lock or lane held by another, another app running), 3 for recent
input, 4 when the app doesn't start, 5 when the run aborts (the app vanished, the screen locked),
6 when the defaults couldn't be restored exactly, 8 when it was killed.
"""

from __future__ import annotations

import argparse
import math
import os
import plistlib
import re
import signal
import statistics
import subprocess
import sys
import time
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from xml.parsers.expat import ExpatError

IDLE_RULE_S = 300
SAMPLE_START_S = 5.0
SAMPLE_END_S = 59.5
HALF_S = 60
CYCLE_S = 2 * HALF_S
DEFAULT_APP_ARGS = [
    "-NotchSuiteEnabled", "<true/>",
    "-NotchEnabledModules", "(nowPlaying)",
    "-RebrabNowPlayingFixture", "alternating",
    "-Notch.nowPlaying.visualizerStyle", "bars",
    "-Notch.nowPlaying.earContent", "visualizer",
    "-Notch.nowPlaying.hidesWhilePaused", "<false/>",
]
# Two-sided 95% critical values of Student's t, by degrees of freedom.
T95 = {1: 12.706, 2: 4.303, 3: 3.182, 4: 2.776, 5: 2.571, 6: 2.447, 7: 2.365, 8: 2.306, 9: 2.262,
       10: 2.228, 11: 2.201, 12: 2.179, 13: 2.160, 14: 2.145, 15: 2.131, 16: 2.120, 17: 2.110,
       18: 2.101, 19: 2.093, 20: 2.086, 25: 2.060, 30: 2.042, 40: 2.021, 60: 2.000, 120: 1.980}


def t95(df: int) -> float:
    """The critical value for df, or the next smaller tabled df's (wider, so conservative)."""
    return T95[max(k for k in T95 if k <= df)]


def summarize(diffs: list[float]) -> dict[str, float]:
    n = len(diffs)
    mean = statistics.mean(diffs)
    sd = statistics.stdev(diffs) if n > 1 else math.nan
    half = t95(n - 1) * sd / math.sqrt(n) if n > 1 else math.nan
    return {"n": n, "mean": mean, "sd": sd, "min": min(diffs), "max": max(diffs),
            "median": statistics.median(diffs), "ci_low": mean - half, "ci_high": mean + half}


def parse_cpu_time(text: str) -> float:
    """`ps -o time=` as seconds: [[D-]H:]M:S.ss."""
    days = 0
    if "-" in text:
        day_part, text = text.split("-", 1)
        days = int(day_part)
    total = 0.0
    for part in text.strip().split(":"):
        total = total * 60 + float(part)
    return total + days * 86400


def first_even_minute(after: float) -> float:
    minute = math.ceil(after / 60)
    return float((minute + minute % 2) * 60)


def idle_needed(cycle_start: float, now: float) -> int:
    """HID idle a cycle needs at its end: none of it may have had input, nor the 300 s before it."""
    return int(IDLE_RULE_S + now - cycle_start)


def run(cmd: list[str]) -> str:
    return subprocess.run(cmd, capture_output=True, text=True).stdout


def pids_named(name: str) -> list[int]:
    return [int(p) for p in run(["pgrep", "-x", name]).split()]


def executable_path(pid: int) -> str:
    # `comm` is the executable's path on macOS; the command line (`args`) is never read.
    return run(["ps", "-o", "comm=", "-p", str(pid)]).strip()


def hid_idle() -> int:
    match = re.search(r'"HIDIdleTime" = (\d+)', run(["ioreg", "-c", "IOHIDSystem", "-d", "4"]))
    return int(match.group(1)) // 1_000_000_000 if match else 0


def screen_locked() -> bool:
    return '"CGSSessionScreenIsLocked"=Yes' in run(["ioreg", "-n", "Root", "-d1"])


def load1() -> float:
    return os.getloadavg()[0]


def windowserver_cpu() -> float:
    pids = pids_named("WindowServer")
    if not pids:
        raise RuntimeError("WindowServer isn't running")
    return parse_cpu_time(run(["ps", "-o", "time=", "-p", str(pids[0])]))


def sleep_until(when: float) -> None:
    time.sleep(max(0.0, when - time.time()))


def stamp() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


STOP_SIGNALS = (signal.SIGTERM, signal.SIGINT, signal.SIGHUP)


@contextmanager
def defer_stop():
    """Defer cancellation until an acquired lock has a recorded owner."""
    previous_mask = signal.pthread_sigmask(signal.SIG_BLOCK, STOP_SIGNALS)
    try:
        yield
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, previous_mask)


class Lane:
    """One of build-lock.sh's lanes: an atomic mkdir, an owner file, a stale holder taken over."""

    def __init__(self, path: Path, task: str):
        self.path, self.task, self.held = path, task, False

    def holder(self) -> str | None:
        try:
            return (self.path / "owner").read_text().strip()
        except OSError:
            return None

    def acquire(self, say) -> None:
        waited = False
        while True:
            try:
                with defer_stop():
                    self.path.mkdir()
                    try:
                        (self.path / "owner").write_text(f"{os.getpid()} {stamp()} {self.task}\n")
                    except OSError:
                        self.remove()
                        raise
                    self.held = True
                    return
            except FileExistsError:
                owner = self.holder() or ""
                pid = owner.split(" ", 1)[0]
                if pid.isdigit() and not alive(int(pid)):
                    self.remove()
                    continue
                if not waited:
                    say(f"waiting for {self.path.name}: {owner.split(' ', 1)[-1]}")
                    waited = True
                time.sleep(15)

    def remove(self) -> None:
        for child in self.path.glob("*"):
            child.unlink(missing_ok=True)
        self.path.rmdir()

    def release(self) -> None:
        if self.held and (self.holder() or "").startswith(f"{os.getpid()} "):
            self.remove()
        self.held = False


def alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def wait_gone(pid: int, seconds: float) -> bool:
    deadline = time.time() + seconds
    while time.time() < deadline:
        if not alive(pid):
            return True
        time.sleep(0.25)
    return not alive(pid)


def read_plist(path: Path) -> dict:
    with path.open("rb") as handle:
        return plistlib.load(handle)


def output_is_available(out: Path) -> bool:
    if out.is_symlink():
        return False
    try:
        return not any(out.iterdir())
    except FileNotFoundError:
        return True
    except OSError:
        return False


class Session:
    """The menu bar lock, the defaults export and the app, undone in reverse by `close`."""

    def __init__(self, args, out: Path, say):
        self.args, self.out, self.say = args, out, say
        self.lock = args.build_dir / "menubar-session.lock"
        self.tag = f"task: {args.task} {args.label} (windowserver-paired.py), max {args.max_minutes} min"
        self.backup = out / "defaults-backup.plist"
        self.output_claim = out / ".windowserver-paired.lock"
        self.claim_stat: os.stat_result | None = None
        self.lock_stat: os.stat_result | None = None
        self.exported = False
        self.app_pid: int | None = None
        self.executable = str(args.app.resolve() / "Contents" / "MacOS" / "Rebrab")

    def take_lock(self) -> bool:
        try:
            with defer_stop():
                fd = os.open(self.lock, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644)
                with os.fdopen(fd, "w") as handle:
                    self.lock_stat = os.fstat(handle.fileno())
                    handle.write(f"{self.tag}, started {stamp()}\n")
        except FileExistsError:
            return False
        time.sleep(4)
        return self.owns_lock() and self.lock.read_text().startswith(f"{self.tag}, started ")

    def owns_lock(self) -> bool:
        if self.lock_stat is None:
            return False
        try:
            return os.path.samestat(self.lock.stat(follow_symlinks=False), self.lock_stat)
        except FileNotFoundError:
            return False

    def prepare_output(self) -> None:
        """Allow empty retries and preserve any prior result or recovery export."""
        self.out.mkdir(parents=True, exist_ok=True)
        if self.out.is_symlink():
            raise FileExistsError(self.out)
        # Runs can use different build lanes and still target this same output.
        with defer_stop():
            fd = os.open(self.output_claim, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, "w") as handle:
                self.claim_stat = os.fstat(handle.fileno())
        if any(entry != self.output_claim for entry in self.out.iterdir()):
            raise FileExistsError(self.out)

    def release_output(self) -> None:
        if self.claim_stat is None:
            return
        try:
            if os.path.samestat(self.output_claim.stat(follow_symlinks=False), self.claim_stat):
                self.output_claim.unlink()
        except FileNotFoundError:
            pass
        finally:
            self.claim_stat = None

    def export_defaults(self) -> bool:
        self.exported = subprocess.run(["defaults", "export", self.args.domain, str(self.backup)]).returncode == 0
        return self.exported

    def launch(self) -> bool:
        before = set(pids_named("Rebrab"))
        subprocess.run(["open", "-n", "-a", str(self.args.app), "--args", "-RebrabSkipOnboardingForTesting", "YES",
                        *DEFAULT_APP_ARGS, *self.args.app_args])
        for _ in range(30):
            time.sleep(1)
            for pid in set(pids_named("Rebrab")) - before:
                if executable_path(pid) == self.executable:
                    self.app_pid = pid
                    return True
        return False

    def ours(self) -> bool:
        """The launched pid still runs and is still this bundle's executable (not a reused pid)."""
        return bool(self.app_pid) and alive(self.app_pid) and executable_path(self.app_pid) == self.executable

    def quit_app(self) -> None:
        """Asks the exact pid to terminate, so the app takes its own quit path; SIGTERM only after 10 s."""
        if not self.ours():
            return
        script = ('ObjC.import("AppKit"); '
                  f"$.NSRunningApplication.runningApplicationWithProcessIdentifier({int(self.app_pid)}).terminate")
        try:
            subprocess.run(["/usr/bin/osascript", "-l", "JavaScript", "-e", script], capture_output=True, timeout=5)
        except subprocess.TimeoutExpired:
            self.say("the graceful quit request timed out")
        if wait_gone(self.app_pid, 10):
            self.say(f"app pid {self.app_pid} quit")
            return
        if self.ours():
            self.say(f"app pid {self.app_pid} didn't quit in 10 s; sending SIGTERM")
            try:
                os.kill(self.app_pid, signal.SIGTERM)
            except ProcessLookupError:
                return
            if not wait_gone(self.app_pid, 10):
                self.say(f"app pid {self.app_pid} still runs after SIGTERM; its defaults may change after the restore")

    def close(self) -> bool:
        """Quits the app by pid, restores the domain exactly, then releases the lock. True if restored."""
        try:
            self.quit_app()
            if not self.exported:
                return True
            after = self.out / "defaults-after.plist"
            subprocess.run(["defaults", "export", self.args.domain, str(after)], check=True)
            backup = read_plist(self.backup)
            delete_failures = 0
            for key in read_plist(after).keys() - backup.keys():
                try:
                    result = subprocess.run(["defaults", "delete", self.args.domain, key], capture_output=True)
                    delete_failures += result.returncode != 0
                except OSError:
                    delete_failures += 1
            if delete_failures:
                self.say(f"{delete_failures} preference deletions failed; continuing with the backup import")
            subprocess.run(["defaults", "import", self.args.domain, str(self.backup)], check=True)
            check = self.out / "defaults-restored.plist"
            subprocess.run(["defaults", "export", self.args.domain, str(check)], check=True)
            restored = read_plist(check) == backup
            self.say(f"defaults {'restored exactly' if restored else 'NOT restored exactly'} ({len(backup)} keys)")
            after.unlink(missing_ok=True)
            check.unlink(missing_ok=True)
            if restored:
                self.backup.unlink(missing_ok=True)
            return restored
        except (OSError, ValueError, ExpatError, subprocess.SubprocessError) as error:
            self.say(f"session cleanup failed ({type(error).__name__})")
            return False
        finally:
            try:
                self.release_output()
            finally:
                if self.owns_lock():
                    self.lock.unlink()
                    self.say(f"menu bar lock released {stamp()}")
                self.lock_stat = None


def preflight(args) -> tuple[int, list[str]]:
    """The checks before anything is touched: (exit status, problems)."""
    problems, status = [], 0
    if not output_is_available(args.out / args.label):
        problems.append("the output directory already contains a run or is unavailable")
        status = 2
    if not (args.app / "Contents" / "MacOS" / "Rebrab").exists():
        problems.append(f"{args.app} isn't a Rebrab app bundle")
        status = 2
    lock = args.build_dir / "menubar-session.lock"
    if lock.exists():
        problems.append("the menu bar session lock is held")
        status = 2
    for name in ("Bartender", "Thaw", "Rebrab"):
        if pids_named(name):
            problems.append(f"{name} is running")
            status = 2
    if screen_locked():
        problems.append("the screen is locked")
        status = 2
    idle = hid_idle()
    if idle < IDLE_RULE_S:
        problems.append(f"input in the last {IDLE_RULE_S} s (HID idle {idle} s)")
        status = status or 3
    return status, problems


def shared_build_dir() -> Path | None:
    """Coordinate across linked worktrees. An exported source tree must choose a lock directory."""
    repo = Path(__file__).resolve().parents[2]
    try:
        common = subprocess.check_output(
            ["git", "-C", str(repo), "rev-parse", "--path-format=absolute", "--git-common-dir"],
            text=True, stderr=subprocess.DEVNULL,
        ).strip()
    except (OSError, subprocess.CalledProcessError):
        return None
    if not common or not Path(common).is_absolute():
        return None
    return Path(common).resolve().parent / ".build"


def main() -> int:
    argv = sys.argv[1:]
    app_args: list[str] = []
    if "--" in argv:
        split = argv.index("--")
        argv, app_args = argv[:split], argv[split + 1:]
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("app", type=Path, help="a signed Debug Rebrab.app")
    parser.add_argument("label", help="names the run and its output folder")
    parser.add_argument("--cycles", type=int, default=10, help="counted cycles (default 10)")
    parser.add_argument("--replacements", type=int, default=3, help="failed cycles replaced (default 3)")
    parser.add_argument("--warmup", type=int, default=120, help="seconds before the first cycle, at least")
    parser.add_argument("--out", type=Path, default=Path(os.environ.get("TMPDIR", "/tmp")) / "windowserver-paired")
    parser.add_argument("--task", default="paired visualizer", help="names the locks' holder")
    parser.add_argument("--build-dir", type=Path, help="where the lanes and the menu bar lock live (default: shared Git checkout)")
    parser.add_argument("--domain", default="com.amanthanvi.rebrab.dev", help="the defaults domain to restore")
    parser.add_argument("--dry-run", action="store_true", help="report the checks and the plan; touch nothing")
    args = parser.parse_args(argv)
    args.app_args = app_args
    if args.build_dir is None:
        args.build_dir = shared_build_dir()
        if args.build_dir is None:
            parser.error("use --build-dir to specify the shared lock directory outside a Git checkout")
    if args.cycles < 2 or args.replacements < 0:
        parser.error("--cycles must be at least 2 and --replacements at least 0")
    if not args.label or "/" in args.label or args.label in (".", ".."):
        parser.error("label must be a single directory name")
    total_cycles = args.cycles + args.replacements
    args.max_minutes = math.ceil((args.warmup + 2 * HALF_S + total_cycles * CYCLE_S) / 60) + 2

    out = args.out / args.label

    def say(text: str) -> None:
        print(f"{args.label}: {text}", flush=True)

    status, problems = preflight(args)
    if args.dry_run:
        say(f"dry run, nothing touched; would hold both lanes and the menu bar lock up to {args.max_minutes} min")
        say(f"app {args.app}; domain {args.domain}; {args.cycles} counted cycles, up to {args.replacements} replaced")
        say(f"app args: -RebrabSkipOnboardingForTesting YES {' '.join(DEFAULT_APP_ARGS + app_args)}")
        say(f"load {load1():.2f}; HID idle {hid_idle()} s; output to {out}")
        say("would quit the app by its exact pid through NSRunningApplication terminate, SIGTERM only after 10 s")
        for lane in ("xcodebuild", "packages"):
            holder = Lane(args.build_dir / f"{lane}.lock.d", "").holder()
            say(f"{lane} lane: {'held by ' + holder.split(' ', 1)[-1] if holder else 'free'}")
        say("ready to start" if not problems else "wouldn't start: " + "; ".join(problems))
        return status
    if problems:
        say("not starting: " + "; ".join(problems))
        return status

    task = f"{args.task} {args.label}"
    lanes = [Lane(args.build_dir / "xcodebuild.lock.d", task), Lane(args.build_dir / "packages.lock.d", task)]
    session = Session(args, out, say)

    def stop(signum, _frame):
        raise KeyboardInterrupt(signal.Signals(signum).name)

    for signum in STOP_SIGNALS:
        signal.signal(signum, stop)

    try:
        for lane in lanes:
            lane.acquire(say)
        say(f"holding both lanes {stamp()}")
        # Waiting for a lane may have taken a while; the start rules hold again now.
        status, problems = preflight(args)
        if problems:
            say("not starting: " + "; ".join(problems))
            return status
        if not session.take_lock():
            say("lost the menu bar lock race")
            return 2
        try:
            session.prepare_output()
        except OSError:
            say(f"output must be a writable, empty directory: {out}")
            return 2
        if not session.export_defaults():
            say("couldn't export the defaults")
            return 2
        start_load = load1()
        if not session.launch():
            say("the app didn't start")
            return 4
        say(f"app pid {session.app_pid}, started {stamp()}, load {start_load:.2f}")
        return measure(args, session, out, say, start_load)
    except KeyboardInterrupt as signal_name:
        say(f"stopped by {signal_name}, not a valid run")
        return 8
    finally:
        for signum in STOP_SIGNALS:
            signal.signal(signum, signal.SIG_IGN)
        try:
            restored = session.close()
        finally:
            for lane in reversed(lanes):
                try:
                    lane.release()
                except OSError as error:
                    say(f"could not release {lane.path.name} ({type(error).__name__})")
        if not restored:
            say("the defaults weren't restored exactly")
            if session.backup.is_file():
                say(f"recovery export: {session.backup}")
            sys.exit(6)


def measure(args, session: Session, out: Path, say, start_load: float) -> int:
    first = first_even_minute(time.time() + args.warmup)
    counted: list[float] = []
    dropped, cycle, abort, stopped = 0, 0, "", ""
    lines: list[str] = []
    with (out / "cycles.txt").open("w") as log:
        while len(counted) < args.cycles:
            cycle += 1
            base = first + (cycle - 1) * CYCLE_S
            rates, loads = [], []
            for half_start in (base, base + HALF_S):
                sleep_until(half_start + SAMPLE_START_S)
                t0, c0, l0 = time.time(), windowserver_cpu(), load1()
                sleep_until(half_start + SAMPLE_END_S)
                t1, c1, l1 = time.time(), windowserver_cpu(), load1()
                rates.append((c1 - c0) / (t1 - t0) * 100)
                loads.append((l0, l1))
                if not alive(session.app_pid):
                    abort = "the app vanished"
                elif screen_locked():
                    abort = "the screen locked"
                if abort:
                    break
            if abort:
                break
            idle, need = hid_idle(), idle_needed(base, time.time())
            diff = rates[0] - rates[1]
            line = (f"cycle {cycle}: playing={rates[0]:.3f} paused={rates[1]:.3f} diff={diff:.3f} "
                    f"load_playing={loads[0][0]:.2f}->{loads[0][1]:.2f} load_paused={loads[1][0]:.2f}->{loads[1][1]:.2f} "
                    f"hid_idle_end={idle}s need={need}s")
            if idle >= need:
                counted.append(diff)
            else:
                dropped += 1
                line = "DROPPED (idle rule) " + line
            log.write(line + "\n")
            log.flush()
            lines.append(line)
            say(line)
            if dropped > args.replacements:
                stopped = f"stopped: a drop past the {args.replacements} replacements"
                break
    end_load = load1()
    parts = [f"load {start_load:.2f} -> {end_load:.2f}", f"dropped={dropped}"]
    if len(counted) >= 2:
        s = summarize(counted)
        parts.insert(0, (f"n={s['n']} mean_diff={s['mean']:.3f} stdev={s['sd']:.3f} min={s['min']:.3f} "
                         f"max={s['max']:.3f} median={s['median']:.3f} ci95={s['ci_low']:.3f}..{s['ci_high']:.3f}"))
    else:
        parts.insert(0, f"n={len(counted)}")
    for note in (abort and f"ABORTED ({abort})", stopped):
        if note:
            parts.insert(0, note)
    summary = "; ".join(parts)
    (out / "summary.txt").write_text(summary + "\n")
    print("\n| Cycle | Playing | Paused | Diff | Load, playing | Load, paused | HID idle at end |")
    print("|---|---|---|---|---|---|---|")
    for line in lines:
        fields = dict(re.findall(r"(\w+)=(\S+)", line))
        mark = " (dropped)" if line.startswith("DROPPED") else ""
        number = re.search(r"cycle (\d+)", line).group(1)
        print(f"| {number}{mark} | {fields['playing']} | {fields['paused']} | {fields['diff']} | "
              f"{fields['load_playing']} | {fields['load_paused']} | {fields['hid_idle_end']} |")
    say(summary)
    return 5 if abort else 0


if __name__ == "__main__":
    sys.exit(main())
