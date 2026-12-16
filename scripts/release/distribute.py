#!/usr/bin/env python3
"""Make the notarized disk image, matching source archive and checksums. Never pushes or publishes.

Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile
import time

from audit import (ARCHIVE_METADATA, AX_FRAMEWORK, AX_MODULES, DISK_ID, ROOT, TEAM, ReleaseError, check_signature, check_ticket, require, run,
                   source_revision, verify_app, verify_disk)

VERSION = "1.1.0"
BUILD = "5"


def signing_identity():
    output = run("Read Developer ID identities", "security", "find-identity", "-v", "-p", "codesigning").decode()
    identities = set(re.findall(r'^\s*\d+\)\s+([0-9A-Fa-f]{40})\s+"Developer ID Application: [^"\n]+ \('
                                + TEAM + r'\)"\s*$', output, re.M))
    require(len(identities) == 1, "Expected one valid Developer ID Application identity for the release team.")
    return identities.pop()


def check_acceptance(data):
    try:
        response = json.loads(data)
    except (ValueError, UnicodeError) as error:
        raise ReleaseError("The notary service did not return valid JSON.") from error
    require(isinstance(response, dict) and response.get("status") == "Accepted",
            "The notary service did not accept the submission. Review its history privately.")


def notarize(artifact, target, profile):
    print(f"Submitting the signed {target.suffix} for notarization.", flush=True)
    result = run("Notary submission", "xcrun", "notarytool", "submit", artifact, "--keychain-profile", profile,
                 "--wait", "--timeout", "2h", "--output-format", "json", timeout=7500)
    check_acceptance(result)
    # The ticket may take a short while to propagate after acceptance.
    for delay in (0, 5, 15, 30):
        if delay:
            time.sleep(delay)
        try:
            run("Attach notary ticket", "xcrun", "stapler", "staple", target)
            check_ticket(target)
        except ReleaseError:
            if delay == 30:
                raise
        else:
            print(f"Apple accepted the {target.suffix}. Its stapled ticket validated.", flush=True)
            return


def checksum(path):
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def strip_compiler_metadata(app):
    """Remove only Xcode's known Swift module from a verified staging copy."""
    framework = app / AX_FRAMEWORK
    modules = app / AX_MODULES
    link = framework / "Modules"
    if not modules.exists() and not link.is_symlink():
        return False
    require(modules.is_dir() and not modules.is_symlink() and link.is_symlink()
            and link.resolve() == modules.resolve(), "Unexpected framework layout.")
    for path in modules.rglob("*"):
        require(not path.is_symlink(), "Unexpected module symlink.")
        if path.is_dir():
            require(path == modules / "ThawAXCore.swiftmodule", "Unexpected module directory.")
        else:
            require(path.relative_to(app).as_posix() in ARCHIVE_METADATA, "Unexpected module content.")
    for name in ARCHIVE_METADATA:
        (app / name).unlink(missing_ok=True)
    (modules / "ThawAXCore.swiftmodule").rmdir()
    modules.rmdir()
    link.unlink()
    return True


def prepare_distribution(app, identity):
    """Remove unshipped notch helpers from the staging copy and sign inside out."""
    framework = app / AX_FRAMEWORK
    adapter = app / "Contents/Frameworks/MediaRemoteAdapter.framework"
    hook = app / "Contents/Helpers/rebrab-agent-hook"
    require(adapter.is_dir() and not adapter.is_symlink() and hook.is_file() and not hook.is_symlink(),
            "The archive's development files changed.")
    changed = strip_compiler_metadata(app)
    shutil.rmtree(adapter)
    hook.unlink()
    for bundle in ([framework, app] if changed else [app]):
        run("Re-sign staged bundle", "codesign", "--force", "--sign", identity, "--options", "runtime",
            "--timestamp", "--preserve-metadata=identifier,entitlements,requirements", bundle)


def package(archive, output, profile):
    revision = source_revision()
    require(archive.is_dir() and archive.suffix == ".xcarchive" and not archive.is_symlink(),
            "Use a signed Xcode archive.")
    require(not output.exists() and not output.is_symlink() and output.parent.is_dir(),
            "Choose a new output directory with an existing parent.")
    require(profile and not profile.startswith("-"), "Use the name of a Keychain notary profile.")
    identity = signing_identity()
    archived = archive / "Products/Applications/Rebrab.app"
    verify_app(archived, VERSION, BUILD, revision, notarized=False, archived=True)
    # Use a staging copy so the original archive, signatures and debug symbols are retained.
    with tempfile.TemporaryDirectory(prefix=".rebrab-package-", dir=output.parent) as storage:
        root = Path(storage)
        stage = root / "image"
        stage.mkdir()
        app = stage / "Rebrab.app"
        submission = root / "Rebrab.zip"
        assets = root / "assets"
        assets.mkdir()
        source = assets / f"Rebrab-{VERSION}-source.tar.gz"
        disk = assets / f"Rebrab-{VERSION}.dmg"
        print("Collecting the release commit and pinned dependency sources.", flush=True)
        run("Source archive", sys.executable, "-B", ROOT / "scripts/release/bundle-source.py",
            "--version", VERSION, "--output", source, timeout=1800)
        require(revision == source_revision(), "The release checkout changed while archiving the source.")
        run("Copy signed app", "ditto", "--noextattr", "--noacl", archived, app)
        verify_app(app, VERSION, BUILD, revision, notarized=False, archived=True)
        prepare_distribution(app, identity)
        verify_app(app, VERSION, BUILD, revision, notarized=False)
        run("Application submission archive", "ditto", "-c", "-k", "--keepParent", app, submission)
        notarize(submission, app, profile)
        verify_app(app, VERSION, BUILD, revision, notarized=True)

        (stage / "Applications").symlink_to("/Applications", target_is_directory=True)
        run("Create read-only disk", "hdiutil", "create", "-srcfolder", stage, "-format", "UDZO",
            "-fs", "HFS+", "-volname", "Rebrab", disk, timeout=600)
        run("Sign disk", "codesign", "--sign", identity, "--timestamp", "--identifier", DISK_ID, disk)
        require(check_signature(disk, is_disk=True) == DISK_ID, "Unexpected signature on the new disk.")
        notarize(disk, disk, profile)
        verify_disk(disk, VERSION, BUILD, revision)
        (assets / "SHA256SUMS").write_text(
            "".join(f"{checksum(path)}  {path.name}\n" for path in (disk, source)), encoding="ascii",
        )
        for path in assets.iterdir():
            path.chmod(0o644)
        require(revision == source_revision(), "The release checkout changed while packaging.")
        require(not output.exists() and not output.is_symlink(), "The output path is now occupied.")
        assets.rename(output)
    print(f"Prepared the three release assets for {revision}. No files were published.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True, help="a new directory for the three uploadable assets")
    parser.add_argument("--notary-profile", required=True, help="a profile name already stored in Keychain")
    args = parser.parse_args()
    os.umask(0o022)
    try:
        package(args.archive.absolute(), args.output.absolute(), args.notary_profile)
    except ReleaseError as error:
        print(f"distribute: {error}", file=sys.stderr)
        return 1
    except (OSError, ValueError) as error:
        print(f"distribute: could not complete release ({type(error).__name__})", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
