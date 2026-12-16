#!/usr/bin/env python3
"""Verify the distribution build, including code outside standard bundle locations.

Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import argparse
from collections import Counter
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
APP_ID = "com.amanthanvi.rebrab"
TEAM = "3SW53F7NYJ"
GROUP = TEAM + "." + APP_ID
MINIMUM_OS = "27.2"
REQUIREMENT = (
    'anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists '
    f'and certificate leaf[subject.OU] = "{TEAM}"'
)
EXTRAS = "focus timemachine timer airdrop nowplaying user textinput space slot1 slot2 slot3 slot4 slot5 slot6".split()
MODULES = {"automation": "Scripts", "triggers": "Triggers", "widgets": "Widgets"}
BUNDLE_IDS = {
    APP_ID, APP_ID + ".ThawControls", APP_ID + ".MenuBarCaptureService",
    *(APP_ID + ".extra." + role for role in EXTRAS),
    *(APP_ID + ".module." + module for module in MODULES),
}
HELPER_FRAMEWORKS = {
    "RebrabAXHelper": ("ThawAXCore", "thawax.ThawAXCore"),
    "rebrab-agent-hook": ("AgentHookProtocol", "notchagents.AgentHookProtocol"),
}
HELPERS = set(HELPER_FRAMEWORKS)
FRAMEWORKS = {
    APP_ID + ".MediaRemoteAdapter",
    "compactslider.CompactSlider", "menubarmodel.MenuBarModel",
    "swift-subprocess.Subprocess", "thawconcurrency.ThawConcurrency",
    "thawmodulekit.ThawModuleKit", "thawui.ThawUI",
    *(identifier for _, identifier in HELPER_FRAMEWORKS.values()),
}
# Signature identifiers of every embedded image, including the two frameworks in the XPC service.
EXPECTED_CODE = Counter(BUNDLE_IDS | HELPERS | FRAMEWORKS)
EXPECTED_CODE.update(["menubarmodel.MenuBarModel", "thawconcurrency.ThawConcurrency"])
MACHO_MAGICS = {bytes.fromhex(v) for v in (
    "feedface", "cefaedfe", "feedfacf", "cffaedfe", "cafebabe", "bebafeca", "cafebabf", "bfbafeca"
)}


class ReleaseError(Exception):
    """A diagnostic safe to print on a release host."""


def require(condition, message):
    if not condition:
        raise ReleaseError(message)


def run(label, *args, timeout=120, stderr=False):
    """Fail closed without printing credentials, local signing details or command lines."""
    try:
        result = subprocess.run(
            args, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False,
            env={**os.environ, "LC_ALL": "C"}, timeout=timeout,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise ReleaseError(f"{label} failed ({type(error).__name__})") from error
    require(result.returncode == 0, f"{label} failed (exit {result.returncode})")
    return result.stderr if stderr else result.stdout


def git(*args):
    return run("Source revision check", "git", *args).decode().strip()


def source_revision():
    require(not git("status", "--porcelain=v1", "--untracked-files=normal", "--ignore-submodules=none"),
            "The release checkout must be clean.")
    head = git("rev-parse", "--verify", "HEAD^{commit}")
    require(re.fullmatch("[0-9a-f]{40}", head), "Missing full release commit.")
    return head


def read_plist(path):
    try:
        data = plistlib.loads(path.read_bytes())
    except (OSError, ValueError, plistlib.InvalidFileException) as error:
        raise ReleaseError(f"Could not parse {path.name}") from error
    require(isinstance(data, dict), f"Expected a dictionary in {path.name}")
    return data


def check_version(info, version, build, revision):
    identifier = info.get("CFBundleIdentifier")
    require(identifier in BUNDLE_IDS, "Unexpected app or service identifier.")
    require(info.get("CFBundleShortVersionString") == version, f"Wrong version in {identifier}")
    require(info.get("CFBundleVersion") == build, f"Wrong build in {identifier}")
    require(info.get("LSMinimumSystemVersion") == MINIMUM_OS, f"Wrong macOS requirement in {identifier}")
    if identifier in {APP_ID, APP_ID + ".MenuBarCaptureService"}:
        stamp = info.get("GitCommitSHA", "")
        require(re.fullmatch("[0-9a-f]{12,40}", stamp) and revision.startswith(stamp),
                f"Missing, dirty or mismatched source revision in {identifier}")
    if identifier == APP_ID:
        require(info.get("CFBundleExecutable") == "Rebrab" and info.get("LSUIElement") is True,
                "Expected the release menu bar executable.")
        require(info.get("RebrabAppGroup") == GROUP, "Wrong shared container.")
        schemes = [s for entry in info.get("CFBundleURLTypes", []) for s in entry.get("CFBundleURLSchemes", [])]
        require(schemes == ["rebrab"], "Unexpected URL scheme.")
        require(info.get("ThawRepositoryURL") == "https://github.com/amanthanvi/rebrab",
                "Wrong release repository.")
        require(info.get("NSAppleScriptEnabled") is True and info.get("OSAScriptingDefinition") == "Rebrab.sdef",
                "Missing scripting dictionary declaration.")
        required = ("NSCalendarsFullAccessUsageDescription", "NSLocationUsageDescription",
                    "NSLocationWhenInUseUsageDescription", "NSBluetoothAlwaysUsageDescription",
                    "NSAppleEventsUsageDescription", "NSLocalNetworkUsageDescription")
        require(all(isinstance(info.get(k), str) and info[k].strip() and "$(" not in info[k] for k in required),
                "Incomplete permission text.")
        require(not any(k in info for k in ("SUFeedURL", "SUEnableAutomaticChecks", "ThawChangelogURL")),
                "Unexpected automatic update or release-note configuration.")
    return identifier


def check_entitlements(identifier, entitlements):
    prefix = "com.apple.security."
    shared = {prefix + "application-groups": [GROUP]}
    expected = {
        APP_ID: {
            **shared,
            prefix + "files.bookmarks.app-scope": True,
            prefix + "files.user-selected.read-write": True,
            prefix + "automation.apple-events": True,
            prefix + "personal-information.location": True,
            prefix + "personal-information.calendars": True,
        },
        APP_ID + ".ThawControls": {**shared, prefix + "app-sandbox": True},
        APP_ID + ".module.triggers": {prefix + "personal-information.location": True},
        APP_ID + ".module.widgets": {prefix + "automation.apple-events": True},
    }.get(identifier, {})
    require(entitlements == expected, f"Unexpected or missing entitlements in {identifier}")


def check_signature(path, is_disk=False):
    run(f"Developer ID verification for {path.name}", "codesign", "--verify", "--strict", "-R", "=" + REQUIREMENT, path)
    description = run("Read signature", "codesign", "--display", "--verbose=4", path, stderr=True).decode()
    match = re.search(r"^Identifier=(.+)$", description, re.M)
    require(match and f"TeamIdentifier={TEAM}\n" in description and "Authority=Developer ID Application:" in description,
            f"Wrong signing identity on {path.name}")
    identifier = match.group(1)
    require(re.search(r"^Timestamp=.+$", description, re.M), f"No secure timestamp on {path.name}")
    if is_disk:
        return identifier
    require(re.search(r"^CodeDirectory .*\([^)]*\bruntime\b", description, re.M),
            f"Hardened runtime missing on {path.name}")
    raw = run("Read entitlements", "codesign", "--display", "--entitlements", ":-", path)
    check_entitlements(identifier, plistlib.loads(raw) if raw else {})
    require(run("Check architecture", "lipo", "-archs", path).strip() == b"arm64", f"Wrong architecture on {path.name}")
    return identifier


EXECUTABLE_RESOURCE = "Contents/Frameworks/MediaRemoteAdapter.framework/Versions/A/Resources/mediaremote-adapter.pl"
DISK_ID = APP_ID + ".dmg"
MODULE_FILES = {"arm64-apple-macos." + extension for extension in ("swiftmodule", "swiftdoc", "abi.json")}
# Only Xcode's two implicit helper frameworks can carry compiler files into staging.
ARCHIVE_METADATA = {
    f"Contents/Frameworks/{name}.framework/Versions/A/Modules/{name}.swiftmodule/{file}"
    for name, _ in HELPER_FRAMEWORKS.values() for file in MODULE_FILES
}


def check_compiler_modules(app, *, archived):
    """Validate both framework trees before removing anything from a staging copy."""
    for name, _ in HELPER_FRAMEWORKS.values():
        framework = app / "Contents/Frameworks" / (name + ".framework")
        versions = framework / "Versions"
        current = versions / "Current"
        modules = versions / "A/Modules"
        link = framework / "Modules"
        require(all(p.is_dir() and not p.is_symlink() for p in
                    (app / "Contents", framework.parent, framework, versions, versions / "A"))
                and current.is_symlink() and os.readlink(current) == "A", "Unexpected framework layout.")
        if not archived:
            require(not any(p.is_symlink() or p.exists() for p in (link, modules)),
                    "Private module directory in the distribution.")
            continue
        require(link.is_symlink() and os.readlink(link) == "Versions/Current/Modules"
                and modules.is_dir() and not modules.is_symlink(), "Unexpected module layout.")
        module = modules / (name + ".swiftmodule")
        require(set(modules.iterdir()) == {module} and module.is_dir() and not module.is_symlink()
                and {p.name for p in module.iterdir()} == MODULE_FILES, "Unexpected module inventory.")
        for path in module.iterdir():
            require(path.is_file() and not path.is_symlink() and stat.S_IMODE(path.stat().st_mode) == 0o644,
                    "Unexpected compiler metadata.")


def check_file(path, app, *, archived=False):
    """Return whether a regular file is a Mach-O image. Refuse unexpected payloads."""
    mode = path.lstat().st_mode
    if stat.S_ISLNK(mode):
        require(not Path(os.readlink(path)).is_absolute(), "Absolute symlink in the app.")
        try:
            target = path.resolve(strict=True)
        except (RuntimeError, OSError) as error:
            raise ReleaseError("Broken or recursive symlink in the app.") from error
        require(app in target.parents, "Symlink points outside the app.")
        return False
    if stat.S_ISDIR(mode):
        require(stat.S_IMODE(mode) == 0o755, "Unexpected directory mode.")
        return False
    require(stat.S_ISREG(mode), "Special file in the app.")
    relative = path.relative_to(app).as_posix()
    if archived and relative in ARCHIVE_METADATA:
        require(stat.S_IMODE(mode) == 0o644, "Executable compiler metadata.")
        return False
    require(relative not in ARCHIVE_METADATA, "Private compiler metadata in the distribution.")
    require(not path.name.endswith((".swiftmodule", ".swiftdoc", ".swiftinterface", ".dSYM", ".map", ".abi.json")),
            "Development metadata in the app.")
    sensitive = [b"/.t3/worktrees/", b"/var/folders/", b"/Library/Developer/Xcode/DerivedData/",
                 os.fsencode(Path.home()), os.fsencode(ROOT)]
    data = path.read_bytes()
    require(not any(marker in data for marker in sensitive), f"Build machine path in {path.name}")
    is_code = data[:4] in MACHO_MAGICS
    expected_mode = 0o755 if is_code or path.relative_to(app).as_posix() == EXECUTABLE_RESOURCE else 0o644
    require(stat.S_IMODE(mode) == expected_mode, f"Unexpected file mode on {path.name}")
    return is_code


def check_linkage(app, images):
    """Every non-system load command in this distribution refers to a checked framework."""
    for image in images:
        listing = run("Read linked libraries", "otool", "-L", image).decode()
        if image.parent == app / "Contents/Helpers" and image.name in HELPER_FRAMEWORKS:
            name, identifier = HELPER_FRAMEWORKS[image.name]
            relative = f"{name}.framework/Versions/A/{name}"
            require(images.get(app / "Contents/Frameworks" / relative) == identifier
                    and f"@rpath/{relative}" in listing.split(), f"Wrong helper dependency for {image.name}")
            commands = run("Read helper load commands", "otool", "-l", image).decode()
            paths = re.findall(r"\bcmd LC_RPATH\s+cmdsize \d+\s+path (\S+)", commands)
            require(paths == ["@executable_path/../Frameworks"], f"Wrong framework search path for {image.name}")
        for line in listing.splitlines()[1:]:
            install_name = line.split(" (compatibility version", 1)[0].strip()
            if install_name.startswith(("/usr/lib/", "/System/Library/")):
                continue
            require(install_name.startswith("@rpath/"), "Unexpected library install name.")
            relative = Path(install_name.removeprefix("@rpath/"))
            require(not relative.is_absolute() and ".." not in relative.parts, "Unsafe library path.")
            candidates = [app / "Contents/Frameworks" / relative]
            if "XPCServices" in image.parts:
                candidates.append(image.parents[1] / "Frameworks" / relative)
            require(any(candidate.resolve() in images for candidate in candidates),
                    f"Missing framework for {image.name}")


def check_ticket(path):
    run("Stapled ticket validation", "xcrun", "stapler", "validate", path)


def check_resources(app, images):
    """The distributed adapter script and scripting interface must match the release commit."""
    adapter = app / "Contents/Frameworks/MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter"
    require(images.get(adapter) == APP_ID + ".MediaRemoteAdapter", "Missing signed media adapter.")
    for resource, source in (
        (EXECUTABLE_RESOURCE, "packages/NotchNowPlaying/Adapter/mediaremote-adapter/bin/mediaremote-adapter.pl"),
        ("Contents/Resources/Rebrab.sdef", "Thaw/Resources/Rebrab.sdef"),
    ):
        path = app / resource
        require(path.is_file() and not path.is_symlink() and path.read_bytes() == (ROOT / source).read_bytes(),
                f"Missing or unexpected {path.name}")


def verify_app(app, version, build, revision, notarized, *, archived=False):
    require(not (archived and notarized), "A private archive is never the notarized payload.")
    require(app.is_dir() and not app.is_symlink() and app.name == "Rebrab.app", "Expected a Rebrab.app directory.")
    app = app.resolve()
    run("Deep app signature verification", "codesign", "--verify", "--deep", "--strict", app)
    run("Bundled notices and changelog", sys.executable, "-B", ROOT / "scripts/check-bundled-notices.py", app)
    run("Packaged translations", sys.executable, "-B", ROOT / "scripts/check-localizations.py", app)
    check_compiler_modules(app, archived=archived)
    images = {}
    bundles = {}
    for path in [app, *sorted(app.rglob("*"))]:
        if check_file(path, app, archived=archived):
            images[path] = check_signature(path)
        elif path.is_dir() and path.suffix in {".app", ".xpc", ".appex"}:
            require(not path.is_symlink(), "A bundle cannot be a symlink.")
            info = read_plist(path / "Contents/Info.plist")
            identifier = check_version(info, version, build, revision)
            executable = info.get("CFBundleExecutable")
            require(executable and Path(executable).name == executable, "Invalid bundle executable name.")
            executable_path = path / "Contents/MacOS" / executable
            require(executable_path not in bundles, "Duplicate executable.")
            bundles[executable_path] = identifier
    require(Counter(images.values()) == EXPECTED_CODE, "Embedded code inventory differs from the reviewed list.")
    check_linkage(app, images)
    require(Counter(bundles.values()) == Counter(BUNDLE_IDS), "App or service inventory differs from the reviewed list.")
    for executable, identifier in bundles.items():
        require(images.get(executable) == identifier, "Bundle and signature identifiers disagree.")
    for name in HELPERS:
        require(images.get(app / "Contents/Helpers" / name) == name, "Missing standalone helper.")
    for name, title in MODULES.items():
        bundle = app / "Contents/Library/Modules" / (title + ".app")
        require(read_plist(bundle / "Contents/Info.plist").get("ThawModuleIdentifier") == name,
                "Wrong module identifier.")
    check_resources(app, images)
    if notarized:
        check_ticket(app)
        run("Gatekeeper application assessment", "spctl", "--assess", "--type", "execute", app)
        run("Distribution policy", "syspolicy_check", "distribution", app)
    print(f"Verified Rebrab {version} ({build}), {len(images)} signed arm64 images, "
          f"{len(bundles)} bundles, source {revision[:12]}, notarized check {'on' if notarized else 'off'}.")


def verify_disk(disk, version, build, revision):
    require(disk.is_file() and not disk.is_symlink() and disk.suffix == ".dmg", "Expected a disk image.")
    disk = disk.resolve()
    require(check_signature(disk, is_disk=True) == DISK_ID, "Unexpected disk signature identifier.")
    check_ticket(disk)
    run("Disk assessment", "spctl", "--assess", "--type", "open", "--context", "context:primary-signature", disk)
    run("Image checksum", "hdiutil", "verify", disk)
    # Never recursively delete a mount point, including if detach fails.
    mount = Path(tempfile.mkdtemp(prefix="rebrab-mounted-")).resolve()
    try:
        run("Mount distribution disk", "hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen",
            "-mountpoint", mount, disk)
        try:
            contents = {p.name for p in mount.iterdir()}
            require(contents - {".fseventsd", ".Trashes", ".Spotlight-V100"} == {"Applications", "Rebrab.app"},
                    "Unexpected disk contents.")
            link = mount / "Applications"
            require(link.is_symlink() and os.readlink(link) == "/Applications", "Missing Applications link.")
            verify_app(mount / "Rebrab.app", version, build, revision, notarized=True)
        finally:
            run("Detach distribution disk", "hdiutil", "detach", mount)
    finally:
        if not os.path.ismount(mount) and mount.is_dir():
            mount.rmdir()
    print("Verified the signed, notarized disk and mounted application.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("artifact", type=Path, help="Rebrab.app or the stapled release disk image")
    parser.add_argument("--version", default="1.2.0")
    parser.add_argument("--build", default="6")
    parser.add_argument("--before-notary", action="store_true", help="audit the signed app before submission")
    parser.add_argument("--archive-input", action="store_true", help="inspect the private Xcode archive before staging")
    args = parser.parse_args()
    try:
        revision = source_revision()
        if args.artifact.suffix == ".dmg":
            require(not (args.before_notary or args.archive_input), "A disk audit requires notarization.")
            verify_disk(args.artifact, args.version, args.build, revision)
        else:
            verify_app(args.artifact, args.version, args.build, revision, not args.before_notary,
                       archived=args.archive_input)
    except ReleaseError as error:
        print(f"audit: {error}", file=sys.stderr)
        return 1
    except (OSError, ValueError, plistlib.InvalidFileException) as error:
        print(f"audit: invalid artifact ({type(error).__name__})", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
