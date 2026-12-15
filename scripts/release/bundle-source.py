#!/usr/bin/env python3
"""Archive Rebrab's clean Git commit and its pinned Swift package source."""

import argparse
from collections import deque
from contextlib import suppress
from dataclasses import dataclass
import gzip
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
import tarfile
import tempfile
import unicodedata


LOCKFILE = "Thaw.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
SOURCE_URL = "https://github.com/amanthanvi/rebrab-macos"
DEPENDENCY_URLS = {
    "compactslider": "https://github.com/buh/CompactSlider",
    "swift-algorithms": "https://github.com/apple/swift-algorithms",
    "swift-async-algorithms": "https://github.com/apple/swift-async-algorithms",
    "swift-collections": "https://github.com/apple/swift-collections",
    "swift-numerics": "https://github.com/apple/swift-numerics.git",
    "swift-subprocess": "https://github.com/swiftlang/swift-subprocess",
    "swift-system": "https://github.com/apple/swift-system",
    "thawui": "https://github.com/thaw-app/ThawUI",
}
REVISION = re.compile(r"[0-9a-f]{40}")
VERSION = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")
MODE = {"100644": 0o644, "100755": 0o755, "120000": 0o777}


class ArchiveError(Exception):
    """A failed check or command whose diagnostic is safe to print."""


@dataclass(frozen=True)
class Pin:
    identity: str
    url: str
    revision: str
    version: str


@dataclass(frozen=True)
class Entry:
    path: str
    mode: str
    blob: str

    @property
    def is_link(self):
        return self.mode == "120000"


def git_environment():
    # Fetch only public, reviewed locations without local URL rewrites, replacements
    # or credential helpers. Ignore caller-supplied Git directory and tracing knobs.
    environment = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
    environment.update(
        GIT_CONFIG_GLOBAL=os.devnull,
        GIT_CONFIG_NOSYSTEM="1",
        GIT_NO_REPLACE_OBJECTS="1",
        GIT_OPTIONAL_LOCKS="0",
        GIT_TERMINAL_PROMPT="0",
    )
    return environment


def git_command(repo, *args):
    return ["git", "-C", str(repo), *args]


def git(repo, label, *args):
    try:
        return subprocess.run(
            git_command(repo, *args), env=git_environment(), check=True,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=180,
        ).stdout
    except (OSError, subprocess.SubprocessError) as error:
        raise ArchiveError(f"Git could not {label}") from error


def read_pins(contents):
    try:
        document = json.loads(contents)
        if document["version"] != 3 or not isinstance(document["pins"], list):
            raise ArchiveError("expected a version 3 SwiftPM lockfile")
        pins = {}
        for item in document["pins"]:
            identity = item["identity"]
            url = item["location"]
            if identity in pins or DEPENDENCY_URLS.get(identity) != url or item["kind"] != "remoteSourceControl":
                raise ArchiveError("the SwiftPM lockfile has an unreviewed or duplicate dependency")
            version = item["state"]["version"]
            revision = item["state"]["revision"]
            if not VERSION.fullmatch(version) or not REVISION.fullmatch(revision):
                raise ArchiveError("a dependency lacks a release version or full commit SHA")
            pins[identity] = Pin(identity, url, revision, version)
        if pins.keys() != DEPENDENCY_URLS.keys():
            raise ArchiveError("the SwiftPM lockfile is missing a reviewed dependency")
        return [pins[identity] for identity in sorted(pins)]
    except (KeyError, TypeError, ValueError) as error:
        raise ArchiveError("could not read the SwiftPM lockfile") from error


def fetch_pin(repo, pin):
    repo.mkdir()
    git(repo, f"initialize a temporary repository for {pin.identity}", "init", "--quiet", "--bare", "--template=")
    git(
        repo, f"fetch the pinned commit for {pin.identity}",
        "-c", "protocol.allow=never", "-c", "protocol.https.allow=always",
        "-c", "transfer.fsckObjects=true",
        "fetch", "--quiet", "--depth=1", "--no-tags", "--no-recurse-submodules", "--", pin.url, pin.revision,
    )
    fetched = git(repo, f"verify the pinned commit for {pin.identity}", "rev-parse", "--verify", "FETCH_HEAD^{commit}")
    if fetched.decode("ascii").strip() != pin.revision:
        raise ArchiveError(f"the fetched commit for {pin.identity} differs from the lockfile")


def path_parts(value):
    if "\\" in value or any(ord(character) < 32 or ord(character) == 127 for character in value):
        raise ArchiveError("a tracked path contains an unsupported character")
    parts = value.split("/")
    if not all(parts):
        raise ArchiveError("a tracked path is absolute or contains an empty component")
    return parts


def mac_path_key(path):
    return unicodedata.normalize("NFD", path).casefold()


def tree_entries(repo, commit, label):
    tree = git(repo, f"list the source for {label}", "ls-tree", "-r", "-z", "--full-tree", commit)
    entries = []
    spelled_paths = {}
    for row in tree.split(b"\0"):
        if not row:
            continue
        metadata, name = row.split(b"\t", 1)
        mode, kind, blob = metadata.decode("ascii").split()
        if kind != "blob" or mode not in MODE:
            raise ArchiveError(f"{label} contains a submodule or an unsupported Git object")
        path = name.decode("utf-8")
        if {".", "..", ".git"}.intersection(mac_path_key(part) for part in path_parts(path)):
            raise ArchiveError(f"{label} contains an unsafe Git path")
        posix_path = PurePosixPath(path)
        for subpath in (posix_path, *posix_path.parents):
            spelling = subpath.as_posix()
            if spelled_paths.setdefault(mac_path_key(spelling), spelling) != spelling:
                raise ArchiveError(f"{label} contains equivalent macOS paths")
        entries.append(Entry(path, mode, blob))
    return sorted(entries, key=lambda entry: entry.path.encode("utf-8"))


def verify_links(links, label):
    """Resolve each link as a filesystem would, keeping resolution inside its source tree."""
    link_targets = {mac_path_key(path): target for path, target in links.items()}
    for source, target in links.items():
        parent = source.split("/")[:-1]
        pending = deque(path_parts(target))
        followed = 0
        while pending:
            part = pending.popleft()
            if part == "..":
                if not parent:
                    raise ArchiveError(f"{label} contains a link that leaves its source tree")
                parent.pop()
            elif part != ".":
                parent.append(part)
                link = link_targets.get(mac_path_key("/".join(parent)))
                if link is not None:
                    followed += 1
                    if followed > 40:
                        raise ArchiveError(f"{label} contains a symbolic link cycle or long link chain")
                    parent.pop()
                    pending.extendleft(reversed(path_parts(link)))


class HashingReader:
    """Hash each blob as it is read by tarfile."""

    def __init__(self, stream):
        self.stream = stream
        self.digest = hashlib.sha256()

    def read(self, size):
        contents = self.stream.read(size)
        self.digest.update(contents)
        return contents


class SourceArchive:
    def __init__(self, archive, root, timestamp):
        self.archive = archive
        self.root = PurePosixPath(root)
        self.timestamp = timestamp
        self.directories = set()

    def metadata(self, name, mode):
        entry = tarfile.TarInfo(name)
        entry.mode = mode
        entry.mtime = self.timestamp
        return entry

    def add_directories(self, directory):
        for path in (*reversed(directory.parents), directory):
            if path == PurePosixPath(".") or path in self.directories:
                continue
            info = self.metadata(path.as_posix(), 0o755)
            info.type = tarfile.DIRTYPE
            self.archive.addfile(info)
            self.directories.add(path)

    def add_tree(self, repo, commit, folder, label, required):
        entries = tree_entries(repo, commit, label)
        licenses = [
            entry.path for entry in entries
            if "/" not in entry.path and not entry.is_link
            and entry.path.upper().startswith(("COPYING", "COPYRIGHT", "LICENSE", "NOTICE"))
        ]
        if not licenses or not required.issubset(entry.path for entry in entries if not entry.is_link):
            raise ArchiveError(f"{label} is missing required source or license files")

        checksum = hashlib.sha256()
        links = {}
        with subprocess.Popen(
            git_command(repo, "cat-file", "--batch"), env=git_environment(),
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        ) as blobs:
            try:
                for entry in entries:
                    self.add_blob(blobs, entry, self.root / folder, checksum, links)
                blobs.stdin.close()
                if blobs.wait() != 0:
                    raise ArchiveError(f"could not read Git blobs for {label}")
            except BaseException:
                blobs.kill()
                raise
        verify_links(links, label)
        return {
            "path": folder,
            "revision": commit,
            "tree": git(repo, f"identify the tree for {label}", "rev-parse", f"{commit}^{{tree}}").decode("ascii").strip(),
            "treeSHA256": checksum.hexdigest(),
            "licenseFiles": licenses,
        }

    def add_blob(self, blobs, entry, directory, checksum, links):
        blob_id = entry.blob.encode("ascii")
        blobs.stdin.write(blob_id + b"\n")
        blobs.stdin.flush()
        header = blobs.stdout.readline().split()
        if len(header) != 3 or header[:2] != [blob_id, b"blob"] or not header[2].isdigit():
            raise ArchiveError("Git returned an unexpected blob header")
        size = int(header[2])
        file_path = directory / entry.path
        self.add_directories(file_path.parent)
        info = self.metadata(file_path.as_posix(), MODE[entry.mode])
        source = HashingReader(blobs.stdout)
        if entry.is_link:
            if size > 4096:
                raise ArchiveError("a symbolic link target is too long")
            target = source.read(size).decode("utf-8")
            path_parts(target)
            links[entry.path] = target
            info.type = tarfile.SYMTYPE
            info.linkname = target
            self.archive.addfile(info)
        else:
            info.size = size
            self.archive.addfile(info, source)
        if blobs.stdout.read(1) != b"\n":
            raise ArchiveError("Git returned an incomplete blob")
        checksum.update(
            entry.mode.encode("ascii") + b"\0" + entry.path.encode("utf-8") + b"\0" + source.digest.hexdigest().encode("ascii") + b"\n"
        )

    def add_manifest(self, manifest):
        contents = (json.dumps(manifest, indent=2, ensure_ascii=False) + "\n").encode("utf-8")
        info = self.metadata((self.root / "SOURCE-MANIFEST.json").as_posix(), 0o644)
        info.size = len(contents)
        self.archive.addfile(info, io.BytesIO(contents))


def bundle(repo, output, version, fetch=fetch_pin):
    if not VERSION.fullmatch(version):
        raise ArchiveError("the release version must use major.minor.patch")
    if output.exists() or output.is_symlink():
        raise ArchiveError("the output already exists")
    if git(repo, "check the worktree", "status", "--porcelain=v1", "--untracked-files=normal", "--ignore-submodules=none"):
        raise ArchiveError("the source checkout must be clean")

    head = git(repo, "identify the source commit", "rev-parse", "--verify", "HEAD^{commit}").decode("ascii").strip()
    timestamp = int(git(repo, "read the commit time", "show", "-s", "--format=%ct", head))
    lockfile = git(repo, "read the committed SwiftPM lockfile", "show", f"{head}:{LOCKFILE}")
    pins = read_pins(lockfile)

    stage = None
    try:
        with tempfile.TemporaryDirectory(prefix="rebrab-source-") as storage:
            with tempfile.NamedTemporaryFile(prefix=".rebrab-source-", dir=output.parent, delete=False) as staging_file:
                stage = Path(staging_file.name)
                with gzip.GzipFile(filename="", fileobj=staging_file, mode="wb", mtime=0) as compressed:
                    with tarfile.open(fileobj=compressed, mode="w|", format=tarfile.PAX_FORMAT) as tar:
                        archive = SourceArchive(tar, f"Rebrab-{version}", timestamp)
                        source = archive.add_tree(repo, head, "Rebrab", "Rebrab", {"LICENSE", "NOTICE", LOCKFILE})
                        dependencies = []
                        for pin in pins:
                            checkout = Path(storage) / pin.identity
                            fetch(checkout, pin)
                            dependency = archive.add_tree(
                                checkout, pin.revision, f"Dependencies/{pin.identity}", pin.identity, {"Package.swift"},
                            )
                            dependencies.append({"identity": pin.identity, "url": pin.url, "version": pin.version, **dependency})
                        archive.add_manifest({
                            "formatVersion": 1,
                            "release": version,
                            "rebrab": {"url": SOURCE_URL, **source},
                            "swiftPackageLock": {"path": f"Rebrab/{LOCKFILE}", "sha256": hashlib.sha256(lockfile).hexdigest()},
                            "dependencies": dependencies,
                        })
        # Publish only a complete file and never replace an existing artifact.
        os.link(stage, output)
    finally:
        if stage is not None:
            with suppress(FileNotFoundError):
                stage.unlink()
    return head


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path, help="new .tar.gz archive file")
    parser.add_argument("--version", default="1.1.0", help="release version (default: %(default)s)")
    args = parser.parse_args()
    repo = Path(__file__).resolve().parents[2]
    try:
        head = bundle(repo, args.output, args.version)
    except ArchiveError as error:
        print(f"bundle-source: {error}", file=sys.stderr)
        return 1
    except (OSError, UnicodeError, ValueError) as error:
        print(f"bundle-source: could not write a complete source archive ({type(error).__name__})", file=sys.stderr)
        return 1
    print(f"Source archive for Rebrab {args.version} contains commit {head} and {len(DEPENDENCY_URLS)} dependencies.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
