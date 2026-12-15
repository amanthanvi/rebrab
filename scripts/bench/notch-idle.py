#!/usr/bin/env python3
# notch-idle.py
# Project: Rebrab
#
# Copyright (C) 2026 Rebrab contributors
# Licensed under the GNU GPLv3
"""Measures one idle run of a Rebrab Debug build for the notch suite's energy budgets.

See docs/BENCHMARKS.md, "Notch suite energy budgets". Summed over the app's processes: every
process whose executable lies inside the bundle (the app, helpers, XPC services, modules) and
every descendant of one (such as the MediaRemote adapter child), each keyed by pid plus start
time:

- mean CPU, from `ps -o time=` every 30 s;
- median physical footprint, from `footprint -j` every 30 s;
- interrupt wakeups per second, from proc_pid_rusage (scripts/bench/proc-rusage.c);
- top's IDLEW column, logged for comparison only;
- the memory plateau: the median of the run's last five 30-second footprint samples (each summed over
  the processes), and its rise over the last five minutes (that median against the one five minutes
  earlier), and how flat the last five samples are (their max minus min). A step inside the last five
  minutes shows in the rise; the spread says whether the run ended flat. Under one build the footprint steps up once by 4 to 5 MB at a random moment, so the median
  of a whole run depends on when the step falls and the plateau is what a slice is judged on
  (ADR 0016 §8, notch S5 amendment). The footprint median is still reported beside it;
- a `footprint -j` category snapshot of every counted process in KB at the end of the run, written to
  `footprint-<label>.json` in DIR.

Usage:
    python3 -I scripts/bench/notch-idle.py <app bundle> <run label>
        [--warmup S] [--duration S] [--out DIR] [-- app args...]

The app is launched through LaunchServices with -RebrabSkipOnboardingForTesting YES plus any app
args (for example -NotchSuiteEnabled '<true/>'), measured, then asked to quit. On a Mac where
Rebrab Dev holds Accessibility this is a live menu bar session: take the menu bar session lock
first (AGENTS.md) and keep the pointer still. Output goes to DIR (default $TMPDIR/notch-bench):
rows in bench-results.csv and one line per run in summary.txt.

The run fails, exits 1 and writes `fail` rows, when the main app pinned at the start (pid and
start time) is missing from any sample or before the quit, a footprint sample can't be read for a
live process, the main app's wakeups can't be read, or the harness itself fails. A counted
process stays counted while it lives, even after it is reparented; one that exits is warned about.
"""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from datetime import datetime, timezone
from pathlib import Path

# A process is a pid plus its start time, so a reused pid is never mistaken for the same process.
Key = tuple[int, str]


class RunFailed(Exception):
    pass


def process_table() -> dict[int, tuple[int, str, str]]:
    """pid -> (ppid, start time, executable path), for every process."""
    out = subprocess.run(["ps", "-axo", "pid=,ppid=,lstart=,comm="], capture_output=True, text=True, check=True).stdout
    table = {}
    for line in out.splitlines():
        # lstart is five fields, such as "Mon Nov 23 09:10:19 2026".
        fields = line.split(None, 7)
        if len(fields) < 8:
            continue
        table[int(fields[0])] = (int(fields[1]), " ".join(fields[2:7]), fields[7])
    return table


def app_processes(app: Path, sticky: set[Key] | None = None) -> tuple[dict[int, Key], int | None]:
    """The bundle's processes and their descendants, and the main app's pid if it runs.

    A process once counted stays counted while it lives (sticky, by pid and start time), so a
    descendant that is reparented to launchd when its bundle parent exits, or that double-forks,
    isn't dropped."""
    table = process_table()
    prefix = f"{app}/"
    main_exe = f"{app}/Contents/MacOS/"
    members = {pid for pid, (_, _, comm) in table.items() if comm.startswith(prefix)}
    members |= {pid for pid, start in (sticky or set()) if pid in table and table[pid][1] == start}
    main = next((pid for pid in members if table[pid][2].startswith(main_exe)), None)
    # Children launched from the bundle, such as the adapter in /usr/bin/perl, count too.
    changed = True
    while changed:
        changed = False
        for pid, (ppid, _, _) in table.items():
            if pid not in members and ppid in members:
                members.add(pid)
                changed = True
    return {pid: (pid, table[pid][1]) for pid in members}, main


def cpu_seconds(pid: int) -> float | None:
    out = subprocess.run(["ps", "-o", "time=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    if not out:
        return None
    days = 0
    if "-" in out:
        day_part, out = out.split("-", 1)
        days = int(day_part)
    total = 0.0
    for part in out.split(":"):
        total = total * 60 + float(part)
    return total + days * 86400


def rusage(tool: Path, pids: list[int]) -> tuple[dict[int, tuple[int, int]], list[int]]:
    """Wakeup counters by pid, and the pids that couldn't be read: those the tool reports as
    `err`, and any it gave no line for (killed or truncated output)."""
    if not pids:
        return {}, []
    out = subprocess.run([str(tool), *map(str, pids)], capture_output=True, text=True).stdout
    result = {}
    for line in out.splitlines():
        fields = line.split()
        if len(fields) == 3:
            result[int(fields[0])] = (int(fields[1]), int(fields[2]))
    return result, [pid for pid in pids if pid not in result]


def plateau(samples: list[float], count: int = 5) -> float:
    """The median of the last `count` samples: the level the footprint sits at at the end of a run."""
    return statistics.median(samples[-count:])


def plateau_rise(samples: list[float], count: int = 5, back: int = 10) -> float | None:
    """The plateau's rise over the last five minutes (`back` samples of 30 s): the last-`count`
    median against the one that ended `back` samples earlier. None when the run is too short."""
    if len(samples) < count + back:
        return None
    return statistics.median(samples[-count:]) - statistics.median(samples[-count - back : -back])


def snapshot_kb(data: dict, pids: list[int]) -> list[dict]:
    """The category breakdown of each pid in KB (footprint reports bytes). Nothing but the process's
    name, its footprint and its categories."""
    out = []
    for process in data.get("processes", []):
        if process.get("pid") not in pids:
            continue
        categories = {
            name: {key: (round(value / 1024) if key != "regions" else value) for key, value in numbers.items()}
            for name, numbers in process.get("categories", {}).items()
        }
        out.append({"name": process.get("name"), "footprint_kb": round(process.get("footprint", 0) / 1024), "categories": categories})
    return out


def footprint_mb(procs: dict[int, Key], keep: list | None = None) -> float:
    """Summed physical footprint of exactly these processes. footprint -p falls back to matching
    names, so its answer is filtered to the pids asked for. A process with no sample fails the
    sample if it is still alive; one that exited meanwhile is dropped with a warning. With `keep`,
    the category snapshot (in KB) of those processes is appended to it."""
    pids = sorted(procs)
    with tempfile.NamedTemporaryFile(suffix=".json") as handle:
        args = ["footprint"]
        for pid in pids:
            args += ["-p", str(pid)]
        subprocess.run([*args, "-j", handle.name], capture_output=True)
        try:
            data = json.load(open(handle.name))
        except (OSError, ValueError) as error:
            raise RunFailed(f"footprint gave no readable sample: {error}") from error
    if keep is not None:
        keep.extend(snapshot_kb(data, pids))
    by_pid = {p.get("pid"): p.get("footprint") for p in data.get("processes", [])}
    missing = [pid for pid in pids if not isinstance(by_pid.get(pid), int)]
    if missing:
        table = process_table()
        alive = [pid for pid in missing if pid in table and table[pid][1] == procs[pid][1]]
        if alive:
            raise RunFailed(f"footprint has no sample for live pid(s) {alive}")
        print(f"warning: pid(s) {missing} exited before footprint read them", file=sys.stderr)
    return sum(by_pid[pid] for pid in pids if pid not in missing) / 1048576


def applescript_string(text: str) -> str:
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


def quit_app(app: Path, sticky: set[Key]) -> bool:
    # By path, not bundle ID: Debug copies share the ID, and the ID can resolve to another copy.
    script = f"tell application (POSIX file {applescript_string(str(app))} as text) to quit"
    subprocess.run(["osascript", "-e", script], capture_output=True)
    for _ in range(100):
        # Quit means every process ever counted is gone, orphaned descendants included.
        if not app_processes(app, sticky)[0]:
            return True
        time.sleep(0.2)
    return False


class TopLog:
    """Streams top's IDLEW for every process and keeps the lines of the app's current processes."""

    def __init__(self, path: Path, duration: int):
        self.pids: set[int] = set()
        self.lock = threading.Lock()
        self.log = open(path, "w")
        self.top = subprocess.Popen(
            ["top", "-l", str(duration), "-s", "1", "-stats", "pid,idlew"],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
        )
        self.thread = threading.Thread(target=self._pump, daemon=True)
        self.thread.start()

    def track(self, pids: set[int]) -> None:
        with self.lock:
            self.pids = set(pids)

    def _pump(self) -> None:
        assert self.top.stdout is not None
        for line in self.top.stdout:
            fields = line.split()
            if not fields:
                continue
            if fields[0] == "PID" or line.startswith("Processes:"):
                self.log.write(line)
                continue
            if fields[0].isdigit():
                with self.lock:
                    wanted = int(fields[0]) in self.pids
                if wanted:
                    self.log.write(line)

    def stop(self) -> None:
        if self.top.poll() is None:
            self.top.terminate()
        self.top.wait()
        self.thread.join(timeout=5)
        self.log.close()


def main() -> int:
    argv = sys.argv[1:]
    app_args: list[str] = []
    if "--" in argv:
        split = argv.index("--")
        argv, app_args = argv[:split], argv[split + 1 :]
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("app", type=Path)
    parser.add_argument("label")
    parser.add_argument("--warmup", type=int, default=120)
    parser.add_argument("--duration", type=int, default=600)
    parser.add_argument("--out", type=Path, default=Path(os.environ.get("TMPDIR", "/tmp")) / "notch-bench")
    args = parser.parse_args(argv)
    if not re.fullmatch(r"[A-Za-z0-9._-]+", args.label):
        parser.error("the label may hold only letters, digits, '.', '_' and '-'")

    app = args.app.resolve()
    info = plistlib.load(open(app / "Contents/Info.plist", "rb"))
    version = info.get("CFBundleShortVersionString", "")
    args.out.mkdir(parents=True, exist_ok=True)
    tool = args.out / "proc-rusage"
    subprocess.run(["clang", "-O2", "-o", str(tool), str(Path(__file__).with_name("proc-rusage.c"))], check=True)

    for name in ("Bartender", "Thaw"):
        if subprocess.run(["pgrep", "-x", name], capture_output=True).returncode == 0:
            print(f"error: {name} is running", file=sys.stderr)
            return 1
    if app_processes(app)[0]:
        print(f"error: {app} is already running", file=sys.stderr)
        return 1

    run_id = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    csv_path = args.out / "bench-results.csv"
    new_csv = not csv_path.exists()
    csv = open(csv_path, "a")
    if new_csv:
        csv.write("run_id,app,app_version,scenario,process,run,seq,t_s,value,unit,status,tool\n")

    def row(scenario: str, seq: int, t: float, value: float, unit: str, status: str, tool_name: str) -> None:
        csv.write(f"{run_id},rebrab,{version},{scenario},app,{args.label},{seq},{t:.0f},{value:.4f},{unit},{status},{tool_name}\n")

    top: TopLog | None = None
    seen: set[Key] = set()
    launched = False
    failure: str | None = None
    elapsed = 0.0
    try:
        subprocess.run(["open", "-n", "-a", str(app), "--args", "-RebrabSkipOnboardingForTesting", "YES", *app_args], check=True)
        launched = True
        for _ in range(50):
            if app_processes(app)[1] is not None:
                break
            time.sleep(0.2)
        else:
            raise RunFailed("the app did not start")
        time.sleep(args.warmup)

        load_start = os.getloadavg()[0]
        start_procs, main_pid = app_processes(app)
        if main_pid is None:
            raise RunFailed("the app quit during the warm-up")
        top = TopLog(args.out / f"top-{args.label}.txt", args.duration)
        top.track(set(start_procs))
        cpu0: dict[Key, float] = {}
        wake0: dict[Key, tuple[int, int]] = {}
        main_key = start_procs[main_pid]
        samples0, failed0 = rusage(tool, list(start_procs))
        if main_pid in failed0:
            raise RunFailed(f"the main app's wakeups can't be read (pid {main_pid})")
        for pid in failed0:
            print(f"warning: wakeups of pid {pid} can't be read at the start", file=sys.stderr)
        for pid, key in start_procs.items():
            cpu0[key] = cpu_seconds(pid) or 0.0
            if pid in samples0:
                wake0[key] = samples0[pid]
        cpu_last: dict[Key, float] = {}
        wake_last: dict[Key, tuple[int, int]] = {}
        seen = set(start_procs.values())
        gone_warned: set[Key] = set()

        start = time.monotonic()
        footprints = []
        seq = 0
        while True:
            elapsed = time.monotonic() - start
            procs, main_now = app_processes(app, seen)
            # The main app is the process pinned at the start: a crash and relaunch between samples fails.
            if main_now is None or procs.get(main_now) != main_key:
                raise RunFailed(f"the main app (pid {main_key[0]}) vanished {elapsed:.0f} s into the run")
            for key in sorted(seen - set(procs.values()) - gone_warned):
                gone_warned.add(key)
                print(f"warning: pid {key[0]} exited {elapsed:.0f} s into the run", file=sys.stderr)
            top.track(set(procs))
            samples, failed = rusage(tool, list(procs))
            if main_now in failed:
                raise RunFailed(f"the main app's wakeups can't be read (pid {main_now})")
            for pid in failed:
                print(f"warning: wakeups of pid {pid} can't be read", file=sys.stderr)
            for pid, key in procs.items():
                # A process that appears during the run counts from zero.
                if key not in seen:
                    seen.add(key)
                    cpu0[key] = 0.0
                    wake0[key] = (0, 0)
                cpu = cpu_seconds(pid)
                if cpu is not None:
                    cpu_last[key] = cpu
                if pid in samples:
                    wake_last[key] = samples[pid]
            last = elapsed >= args.duration
            final_snapshot: list = []
            footprint = footprint_mb(procs, final_snapshot if last else None)
            footprints.append(footprint)
            if last:
                json.dump({"run": args.label, "t_s": round(elapsed), "unit": "KB", "processes": final_snapshot},
                          open(args.out / f"footprint-{args.label}.json", "w"), indent=1)
            row("memory", seq, elapsed, footprint, "MB", "ok", "footprint")
            seq += 1
            if elapsed >= args.duration:
                break
            time.sleep(max(0.0, 30 * seq - (time.monotonic() - start)))
        elapsed = time.monotonic() - start
        procs_end, main_end = app_processes(app, seen)
        if main_end is None or procs_end.get(main_end) != main_key:
            raise RunFailed("the main app was gone before it was asked to quit")

        cpu_total = sum(cpu_last[key] - cpu0.get(key, 0.0) for key in cpu_last)
        intr_total = sum(wake_last[key][0] - wake0.get(key, (0, 0))[0] for key in wake_last)
        idle_total = sum(wake_last[key][1] - wake0.get(key, (0, 0))[1] for key in wake_last)
        cpu_pct = 100 * cpu_total / elapsed
        intr_rate = intr_total / elapsed
        idle_rate = idle_total / elapsed
        fp_median = statistics.median(footprints)
        fp_plateau = plateau(footprints)
        fp_rise = plateau_rise(footprints)
        fp_spread = max(footprints[-5:]) - min(footprints[-5:])
        row("memory_plateau_spread", 0, elapsed, fp_spread, "MB", "ok", "footprint")
        row("memory_plateau", 0, elapsed, fp_plateau, "MB", "ok", "footprint")
        if fp_rise is not None:
            row("memory_plateau_rise_5min", 0, elapsed, fp_rise, "MB", "ok", "footprint")
        row("idle", 0, elapsed, cpu_pct, "pct", "ok", "ps")
        row("wakeups", 0, elapsed, intr_rate, "per_s", "ok", "proc_pid_rusage")
        row("idle_wakeups", 0, elapsed, idle_rate, "per_s", "ok", "proc_pid_rusage")
        line = (
            f"run={args.label} start={run_id} elapsed_s={elapsed:.0f} cpu_pct={cpu_pct:.4f} "
            f"intr_wakeups_per_s={intr_rate:.3f} pkg_idle_wakeups_per_s={idle_rate:.3f} "
            f"footprint_median_mb={fp_median:.2f} footprint_plateau_mb={fp_plateau:.2f} "
            f"plateau_rise_5min_mb={'n/a' if fp_rise is None else f'{fp_rise:.2f}'} "
            f"plateau_spread_mb={fp_spread:.2f} processes_seen={len(seen)} "
            f"load1_start={load_start:.1f} load1_end={os.getloadavg()[0]:.1f}"
        )
    except Exception as error:
        # Any failure, the harness's own included, leaves a fail row and a summary line.
        failure = str(error) if isinstance(error, RunFailed) else f"{type(error).__name__}: {error}"
        row("run", 0, elapsed, 0, "none", "fail", "harness")
        line = f"run={args.label} start={run_id} status=fail reason={failure!r}"
    finally:
        # Each cleanup step runs even if the one before it fails; an interrupt still re-raises after.
        if top is not None:
            try:
                top.stop()
            except Exception as error:
                print(f"warning: top didn't stop cleanly: {error}", file=sys.stderr)
        try:
            quit_ok = quit_app(app, seen) if launched else True
        except Exception as error:
            print(f"warning: quitting the app failed: {error}", file=sys.stderr)
            quit_ok = False
        csv.close()

    print(line)
    with open(args.out / "summary.txt", "a") as summary:
        summary.write(line + "\n")
    if not quit_ok:
        print("warning: the app is still running after quit; quit it by hand", file=sys.stderr)
    if failure is not None:
        print(f"error: {failure}", file=sys.stderr)
        return 1
    return 0 if quit_ok else 1


if __name__ == "__main__":
    sys.exit(main())
