#!/usr/bin/env python3
"""Keeps Thaw/Resources/Localizable.xcstrings in step with the app's string literals (#330).

Xcode adds a new key to a string catalog only when it builds in the IDE. Every build here runs from the
command line, so this script does the IDE's part:

  check         Fails, naming file and line, when a String(localized:), Text, Button or other SwiftUI
                literal in Thaw/ has no key in the catalog. Needs no build: it reads the sources with
                `xcstringstool extract`.
  sync <dir>    Adds the missing keys to the catalog, as Xcode would, from the compiler's .stringsdata in
                the derived data folder <dir>. Build this checkout into <dir> first.
  check-build <dir>
                Fails, naming file and line, when the compiler's own .stringsdata in the derived data folder <dir>
                names a key the catalog lacks. Exact where `check` is a guess: the compiler knows the type of every
                parameter, so it finds the literals `check` can't (those passed to our own LocalizedStringKey,
                String.LocalizationValue and LocalizedStringResource parameters, and the typed values behind them,
                #366). Build this checkout into <dir> first (CI runs it after its build).

  --packages    Add this after the build directory for sync and check-build to include the app's
                Swift packages and the four separately bundled helper catalogs. Build with
                SWIFT_EMIT_LOC_STRINGS=YES so SwiftPM emits the same typed keys as the app.

The check can't see an interpolation's type, so `extract` writes each one as %arg; a catalog key matches if
it has any format specifier there (%@, %lld, %lf, %.1f and so on). The sync uses the compiler's own keys,
which carry the real specifiers.
"""

import json
import os
import re
import subprocess
import sys
import tempfile

# Xcode can record /var or /tmp while Python sees the same checkout under
# /private. Compare physical paths on both sides, keeping checkout boundaries.
ROOT = os.path.realpath(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SOURCES = os.path.join(ROOT, "Thaw")
CATALOG = os.path.join(SOURCES, "Resources", "Localizable.xcstrings")
TABLE = "Localizable"

SPECIFIER = r"%(?:\d+\$)?[-+ #0]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j|L)?[@dDiuUxXoOfFeEgGcCsSaAp]"


def swift_sources():
    paths = []
    for directory, _, names in os.walk(SOURCES):
        paths.extend(os.path.join(directory, name) for name in names if name.endswith(".swift"))
    return sorted(paths)


def catalog_keys():
    with open(CATALOG, encoding="utf-8") as file:
        return set(json.load(file)["strings"])


def extracted_literals(sources):
    """Yields (key, table, path, line) for each literal `xcstringstool extract` finds."""
    with tempfile.TemporaryDirectory() as output:
        result = subprocess.run(
            ["xcrun", "xcstringstool", "extract", "--modern-localizable-strings", "--SwiftUI", "-o", output, *sources],
            capture_output=True,
            text=True,
        )
        if result.returncode != 0:
            sys.exit(f"check-string-catalog: xcstringstool extract failed:\n{result.stderr}")
        for name in sorted(os.listdir(output)):
            with open(os.path.join(output, name), encoding="utf-8") as file:
                data = json.load(file)
            path = os.path.relpath(data["source"], ROOT)
            for table, entries in data.get("tables", {}).items():
                for entry in entries:
                    yield entry["key"], table, path, entry["location"]["startingLine"]


def key_matcher(key):
    """A test for catalog keys: exact for a plain key; any specifier in each %arg's place otherwise."""
    if "%arg" not in key:
        return lambda candidate: candidate == key
    pattern = re.compile("^" + SPECIFIER.join(re.escape(part) for part in key.split("%arg")) + "$")
    return lambda candidate: pattern.match(candidate) is not None


def check():
    keys = catalog_keys()
    interpolated_keys = [key for key in keys if "%" in key]
    missing = []
    seen = {}
    for key, table, path, line in extracted_literals(swift_sources()):
        if table != TABLE:
            missing.append((path, line, key, f'table "{table}", which has no catalog'))
            continue
        if key not in seen:
            matches = key_matcher(key)
            seen[key] = key in keys or any(matches(candidate) for candidate in interpolated_keys)
        if not seen[key]:
            missing.append((path, line, key, None))
    for path, line, key, reason in missing:
        print(f"{path}:{line}: {json.dumps(key, ensure_ascii=False)} is not in {TABLE}.xcstrings"
              + (f" ({reason})" if reason else ""), file=sys.stderr)
    if missing:
        print(f"check-string-catalog: {len(missing)} literal(s) missing. Build this checkout, then run "
              "`python3 scripts/string-catalog.py sync <derived data>` (docs/DEVELOPMENT.md, Strings).",
              file=sys.stderr)
        return 1
    print("check-string-catalog: every literal in Thaw/ has a key in Localizable.xcstrings.")
    return 0


def built_after(source, stringsdata):
    """Whether the compile that made stringsdata ran after source last changed. The compiler doesn't rewrite a
    .stringsdata whose content is unchanged, so an edit that changes no string leaves it older than the source; the
    sibling .o, which the same compile always writes, shows when it ran. The later of the two counts."""
    built = os.path.getmtime(stringsdata)
    sibling = os.path.splitext(stringsdata)[0] + ".o"
    if os.path.exists(sibling):
        built = max(built, os.path.getmtime(sibling))
    return os.path.getmtime(source) <= built


def sources_under(directory):
    return sorted(os.path.join(here, name) for here, _, names in os.walk(directory)
                  for name in names if name.endswith(".swift"))


def sync(derived_data, packages=False):
    """Group sources by the bundle that performs the lookup. Check freshness before modifying any catalog."""
    targets = build_targets(packages)
    current = current_stringsdata(derived_data, targets)
    by_catalog = {}
    for name, directory, catalog, _ in targets:
        if name == "ThawControls":
            continue
        by_catalog.setdefault(catalog, []).extend(sources_under(directory))
    unbuilt = [path for sources in by_catalog.values() for path in sources if path not in current]
    if unbuilt:
        listed = "\n".join(os.path.relpath(path, ROOT) for path in unbuilt[:10])
        sys.exit(f"sync-string-catalog: {len(unbuilt)} source(s) have no up-to-date .stringsdata in "
                 f"{derived_data}; build this checkout there first:\n{listed}")
    for catalog, sources in by_catalog.items():
        sync_catalog(catalog, sources, current)
    return 0


def sync_catalog(catalog, sources, current):
    with open(catalog, encoding="utf-8") as file:
        before = json.load(file)["strings"]
    with tempfile.TemporaryDirectory() as staging:
        # Only keys the catalog lacks go in, and nothing is marked stale, so the sync adds rows and leaves every
        # existing entry, its comment included, as it was. (Given every key, xcstringstool rewrites comments from
        # the code, marks keys it didn't see stale and drops unseen untranslated ones; a key can be used outside
        # Thaw/, from a package or by a computed name, so "unseen" isn't "unused".)
        inputs = []
        for index, source in enumerate(sources):
            data = current[source].copy()
            tables = {table: [entry for entry in entries if entry["key"] not in before]
                      for table, entries in data.get("tables", {}).items() if table == TABLE}
            data["tables"] = {table: entries for table, entries in tables.items() if entries}
            if not data["tables"]:
                continue
            staged = os.path.join(staging, f"{index}.stringsdata")
            with open(staged, "w", encoding="utf-8") as file:
                json.dump(data, file)
            inputs.append(staged)
        if inputs:
            subprocess.run(["xcrun", "xcstringstool", "sync", catalog, "--skip-marking-strings-stale",
                            "--stringsdata", *inputs], check=True)
    with open(catalog, encoding="utf-8") as file:
        after = json.load(file)["strings"]
    altered = [key for key in before if after.get(key) != before[key]]
    if altered:
        sys.exit(f"sync-string-catalog: {len(altered)} existing entries changed, which this sync must not do; "
                 f"undo it with `git checkout {os.path.relpath(catalog, ROOT)}`. First: {altered[0]!r}")
    added = [key for key in after if key not in before]
    interpolated = sum("%" in key for key in added)
    print(f"sync-string-catalog: {os.path.relpath(catalog, ROOT)}: {len(added)} key(s) added ({len(added) - interpolated} plain, {interpolated} "
          f"interpolated) from {len(sources)} sources; existing entries unchanged.")
    return 0


# What check-build covers: a target's sources, the catalog its strings are looked up in, and the name to say when it
# has none yet (that target is then skipped, not failed).
BUILD_TARGETS = [
    ("Thaw", SOURCES, CATALOG, None),
    ("ThawControls", os.path.join(ROOT, "targets", "ThawControls"),
     os.path.join(ROOT, "targets", "ThawControls", "Localizable.xcstrings"), "#365"),
]


# The in-process packages use the app's main bundle. The three modules and the extra helpers
# run in their own processes, so Bundle.main resolves to a different Resources directory there.
HELPER_CATALOGS = {
    "ThawWidgets": "widgets", "ThawTriggers": "triggers",
    "ThawAutomation": "automation", "ThawExtras": "extras",
}
APP_PACKAGES = (
    "MenuBarControl", "MenuBarModel", "NotchAgents", "NotchAudio", "NotchCalendar", "NotchClipboard",
    "NotchCore", "NotchIsland", "NotchNowPlaying", "NotchShelf", "NotchWeather", "ThawAX", "ThawCapture",
    "ThawConcurrency", "ThawLayout", "ThawModuleKit",
)
NOT_IN_APP = {"rebrabctl-mechanism", "NotchModuleTestSupport", "ThawModuleTestSupport"}


def build_targets(packages):
    targets = BUILD_TARGETS.copy()
    if packages:
        for package in (*APP_PACKAGES, *HELPER_CATALOGS):
            folder = os.path.join(ROOT, "packages", package, "Sources")
            if not os.path.isdir(folder):
                continue
            helper = HELPER_CATALOGS.get(package)
            catalog = os.path.join(ROOT, "targets", "Modules", helper, "Localizable.xcstrings") if helper else CATALOG
            for target in sorted(os.listdir(folder)):
                path = os.path.join(folder, target)
                if target not in NOT_IN_APP and os.path.isdir(path) and sources_under(path):
                    targets.append((target, path, catalog, None))
    return targets


def current_stringsdata(derived_data, targets=BUILD_TARGETS):
    """Merge fresh compiler entries for this checkout, including Debug-only and Release-only keys.

    A newer .stringsdata from a stale configuration must not hide an unchanged file whose .o
    proves a more recent compilation. Check each output against its own object file first.
    """
    current = {}
    seen = set()
    roots = tuple(path + os.sep for _, path, _, _ in targets)
    for directory, _, names in os.walk(os.path.join(derived_data, "Build", "Intermediates.noindex")):
        for name in sorted(names):
            if not name.endswith(".stringsdata"):
                continue
            path = os.path.join(directory, name)
            try:
                with open(path, encoding="utf-8") as file:
                    data = json.load(file)
                source = data["source"]
                if not isinstance(source, str) or not os.path.isabs(source):
                    continue
                source = os.path.realpath(source)
            except (OSError, ValueError, TypeError, KeyError):
                continue
            if not source.startswith(roots) or not os.path.isfile(source) or not built_after(source, path):
                continue
            merged = current.setdefault(source, {**data, "source": source, "tables": {}})
            for table, entries in data.get("tables", {}).items():
                for entry in entries:
                    identity = (source, table, entry["key"], entry.get("location", {}).get("startingLine"))
                    if identity not in seen:
                        merged["tables"].setdefault(table, []).append(entry)
                        seen.add(identity)
    return current


def check_build(derived_data, packages=False):
    targets = build_targets(packages)
    current = current_stringsdata(derived_data, targets)
    missing, notes, checked = [], [], 0
    catalog_cache = {}
    for name, directory, catalog_path, issue in targets:
        if not os.path.exists(catalog_path):
            if not issue:
                sys.exit(f"check-string-catalog: missing catalog for {name}: {os.path.relpath(catalog_path, ROOT)}")
            notes.append(f"{name} skipped: it has no catalog yet ({issue}), so its strings can't be checked")
            continue
        if catalog_path not in catalog_cache:
            with open(catalog_path, encoding="utf-8") as file:
                catalog_cache[catalog_path] = set(json.load(file)["strings"])
        keys = catalog_cache[catalog_path]
        sources = sources_under(directory)
        unbuilt = [p for p in sorted(sources) if p not in current]
        if unbuilt:
            listed = "\n".join(os.path.relpath(p, ROOT) for p in unbuilt[:10])
            sys.exit(f"check-string-catalog: {len(unbuilt)} {name} source(s) have no up-to-date .stringsdata in "
                     f"{derived_data}; build this checkout there first:\n{listed}")
        other = {}
        for source in sorted(sources):
            data = current[source]
            path = os.path.relpath(source, ROOT)
            for table, entries in data.get("tables", {}).items():
                if table != TABLE:
                    other[table] = other.get(table, 0) + len(entries)
                    continue
                for entry in entries:
                    checked += 1
                    if entry["key"] not in keys:
                        missing.append((path, entry.get("location", {}).get("startingLine", 0), entry["key"], name))
        for table, count in sorted(other.items()):
            notes.append(f"{name}: {count} entr{'y' if count == 1 else 'ies'} in the table {table}, which has no "
                         "catalog here; not checked")
    for path, line, key, name in missing:
        print(f"{path}:{line}: {json.dumps(key, ensure_ascii=False)} is not in the {name} catalog", file=sys.stderr)
    for note in notes:
        print(f"check-string-catalog: {note}")
    if missing:
        print(f"check-string-catalog: {len(missing)} key(s) the compiler names are missing. Run "
              "`python3 scripts/string-catalog.py sync <derived data>` to add them (docs/DEVELOPMENT.md, Strings).",
              file=sys.stderr)
        return 1
    print(f"check-string-catalog: all {checked} keys the compiler names are in their catalogs.")
    return 0


def main(arguments):
    if arguments == ["check"]:
        return check()
    if len(arguments) in (2, 3) and arguments[2:] in ([], ["--packages"]):
        action = {"sync": sync, "check-build": check_build}.get(arguments[0])
        if action is not None:
            return action(os.path.abspath(arguments[1]), packages=len(arguments) == 3)
    sys.exit(__doc__)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
