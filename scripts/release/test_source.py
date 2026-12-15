"""Offline regression checks for the release source archive."""

import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
import sys
import tarfile
import tempfile
import unittest


SPEC = importlib.util.spec_from_file_location("bundle_source", Path(__file__).with_name("bundle-source.py"))
SOURCE = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = SOURCE
SPEC.loader.exec_module(SOURCE)


def git(repo, *arguments):
    return SOURCE.git(repo, "prepare a local test fixture", *arguments)


def prepare_repo(repo, files):
    repo.mkdir()
    git(repo, "init", "--quiet", "--template=")
    for name, contents in files.items():
        path = repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(contents, encoding="utf-8")


def commit(repo):
    git(repo, "add", "-A")
    git(repo, "-c", "user.name=Release Test", "-c", "user.email=release@example.invalid",
        "-c", "commit.gpgSign=false", "commit", "-qm", "Source archive fixture")
    return git(repo, "rev-parse", "HEAD").decode("ascii").strip()


def pin_document(revision):
    return {
        "version": 3,
        "pins": [
            {
                "identity": name,
                "location": url,
                "kind": "remoteSourceControl",
                "state": {"revision": revision, "version": "1.2.3"},
            }
            for name, url in SOURCE.DEPENDENCY_URLS.items()
        ],
    }


class LockfileTests(unittest.TestCase):
    def test_dependency_provenance(self):
        data = pin_document("b" * 40)
        pins = SOURCE.read_pins(json.dumps(data).encode())
        self.assertEqual([pin.identity for pin in pins], sorted(SOURCE.DEPENDENCY_URLS))
        self.assertTrue(all(pin.revision == "b" * 40 for pin in pins))

        for bad in (
            {"location": "https://github.com/other-owner/other-repo"},
            {"kind": "localSourceControl"},
            {"identity": "unreviewed"},
            {"state": {"revision": "refs/heads/main", "version": "1.2.3"}},
            {"state": {"revision": "b" * 40}},
        ):
            with self.subTest(bad=bad):
                data = pin_document("b" * 40)
                data["pins"][0].update(bad)
                with self.assertRaises(SOURCE.ArchiveError):
                    SOURCE.read_pins(json.dumps(data).encode())

    def test_duplicate_and_missing_pins(self):
        data = pin_document("b" * 40)
        data["pins"].append(data["pins"][0])
        with self.assertRaisesRegex(SOURCE.ArchiveError, "duplicate"):
            SOURCE.read_pins(json.dumps(data).encode())
        del data["pins"][-2:]
        with self.assertRaisesRegex(SOURCE.ArchiveError, "missing"):
            SOURCE.read_pins(json.dumps(data).encode())


class SymbolicLinkTests(unittest.TestCase):
    def test_internal_links(self):
        SOURCE.verify_links({"sub/alias": "../original", "alias": "sub/alias"}, "fixture")

    def test_outside_links(self):
        for links in (
            {"shortcut": "/outside"},
            {"shortcut": "../outside"},
            {"a/shortcut": "../../outside"},
            {"sub/root": "..", "sub/shortcut": "ROOT/../outside"},
            {"shortcut": "sub/shortcut", "sub/shortcut": "../shortcut"},
        ):
            with self.subTest(links=links):
                with self.assertRaises(SOURCE.ArchiveError):
                    SOURCE.verify_links(links, "fixture")


class ArchiveTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="rebrab-source-test-")
        self.addCleanup(temporary.cleanup)
        self.scratch = Path(temporary.name)
        self.dependency = self.scratch / "dependency"
        prepare_repo(self.dependency, {"LICENSE": "Upstream license\n", "Package.swift": "// Package manifest\n"})
        dependency_sha = commit(self.dependency)
        self.repo = self.scratch / "rebrab"
        prepare_repo(self.repo, {
            SOURCE.LOCKFILE: json.dumps(pin_document(dependency_sha)),
            ".gitattributes": "build.sh export-ignore\n",
            ".gitignore": "local-only\n",
            "LICENSE": "GPL-3.0-only fixture\n",
            "NOTICE": "Source notices\n",
            "build.sh": "#!/bin/sh\n",
            "nested/path/alpha.swift": "// Swift\n",
        })
        (self.repo / "build.sh").chmod(0o755)
        (self.repo / "nested/alpha.swift").symlink_to("path/alpha.swift")
        self.head = commit(self.repo)
        (self.repo / "local-only").write_text("not published\n")
        self.output = self.scratch / "source.tar.gz"

    def fake_fetch(self, checkout, _pin):
        shutil.copytree(self.dependency, checkout)

    def test_complete_reproducible_archive(self):
        self.assertEqual(SOURCE.bundle(self.repo, self.output, "1.0.0", fetch=self.fake_fetch), self.head)
        other = self.scratch / "different-output-name.tar.gz"
        SOURCE.bundle(self.repo, other, "1.0.0", fetch=self.fake_fetch)
        self.assertEqual(self.output.read_bytes(), other.read_bytes())

        with tarfile.open(self.output) as archive:
            root = "Rebrab-1.0.0"
            app = f"{root}/Rebrab"
            manifest = json.load(archive.extractfile(f"{root}/SOURCE-MANIFEST.json"))
            self.assertEqual(manifest["rebrab"]["revision"], self.head)
            self.assertEqual(manifest["rebrab"]["licenseFiles"], ["LICENSE", "NOTICE"])
            self.assertEqual(len(manifest["dependencies"]), len(SOURCE.DEPENDENCY_URLS))
            self.assertEqual(archive.getmember(f"{app}/build.sh").mode, 0o755)
            link = archive.getmember(f"{app}/nested/alpha.swift")
            self.assertTrue(link.issym())
            self.assertEqual(link.linkname, "path/alpha.swift")

            self.assertTrue(all(name.startswith(root + "/") or name == root for name in archive.getnames()))
            expected = {path for path in git(self.repo, "ls-files", "-z").decode().split("\0") if path}
            actual = {
                member.name.removeprefix(app + "/")
                for member in archive if member.name.startswith(app + "/") and not member.isdir()
            }
            self.assertEqual(actual, expected)
            self.assert_archive_hashes(archive, root, manifest)

    def assert_archive_hashes(self, archive, root, manifest):
        for tree in [manifest["rebrab"], *manifest["dependencies"]]:
            root_path = f"{root}/{tree['path']}/"
            checksum = hashlib.sha256()
            for item in sorted(archive, key=lambda member: member.name.encode("utf-8")):
                if not item.name.startswith(root_path) or item.isdir():
                    continue
                path = item.name.removeprefix(root_path)
                if item.issym():
                    mode, contents = "120000", item.linkname.encode("utf-8")
                else:
                    mode, contents = f"100{item.mode:o}", archive.extractfile(item).read()
                digest = hashlib.sha256(contents).hexdigest()
                checksum.update(f"{mode}\0{path}\0{digest}\n".encode("utf-8"))
            self.assertEqual(tree["treeSHA256"], checksum.hexdigest())

    def test_dirty_checkout_is_refused(self):
        (self.repo / "scratch").touch()
        with self.assertRaisesRegex(SOURCE.ArchiveError, "clean"):
            SOURCE.bundle(self.repo, self.output, "1.0.0", fetch=self.fake_fetch)
        (self.repo / "scratch").unlink()
        (self.repo / "NOTICE").write_text("dirty\n")
        with self.assertRaisesRegex(SOURCE.ArchiveError, "clean"):
            SOURCE.bundle(self.repo, self.output, "1.0.0", fetch=self.fake_fetch)
        self.assertFalse(self.output.exists())

    def test_output_is_not_replaced(self):
        self.output.write_bytes(b"existing archive")
        with self.assertRaisesRegex(SOURCE.ArchiveError, "already exists"):
            SOURCE.bundle(self.repo, self.output, "1.0.0", fetch=self.fake_fetch)
        self.assertEqual(self.output.read_bytes(), b"existing archive")

    def test_failure_removes_stage(self):
        def fail_fetch(_checkout, _pin):
            raise SOURCE.ArchiveError("failed to fetch")

        with self.assertRaisesRegex(SOURCE.ArchiveError, "failed to fetch"):
            SOURCE.bundle(self.repo, self.output, "1.0.0", fetch=fail_fetch)
        self.assertFalse(self.output.exists())
        self.assertEqual(list(self.scratch.glob(".rebrab-source-*")), [])

    def test_gitlink_is_refused(self):
        git(self.repo, "update-index", "--add", "--cacheinfo", f"160000,{self.head},submodule")
        git(self.repo, "-c", "user.name=Release Test", "-c", "user.email=release@example.invalid",
            "-c", "commit.gpgSign=false", "commit", "-qm", "Fixture with gitlink")
        with self.assertRaisesRegex(SOURCE.ArchiveError, "submodule"):
            SOURCE.tree_entries(self.repo, "HEAD", "fixture")

    def test_escaping_symlink_prevents_publication(self):
        (self.repo / "nested/out").symlink_to("../../outside")
        commit(self.repo)
        with self.assertRaisesRegex(SOURCE.ArchiveError, "leaves its source tree"):
            SOURCE.bundle(self.repo, self.output, "1.0.0", fetch=self.fake_fetch)
        self.assertFalse(self.output.exists())


if __name__ == "__main__":
    unittest.main()
