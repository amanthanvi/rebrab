# Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""Offline tests for the safeguards that run before and after signing."""

from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

import audit
import distribute


def release_info():
    return {
        "CFBundleIdentifier": audit.APP_ID, "CFBundleShortVersionString": "1.0.0",
        "CFBundleVersion": "2", "LSMinimumSystemVersion": "27.2", "GitCommitSHA": "abc123abc123",
        "CFBundleExecutable": "Rebrab", "LSUIElement": True, "RebrabAppGroup": audit.GROUP,
        "CFBundleURLTypes": [{"CFBundleURLSchemes": ["rebrab"]}],
        "NSAppleScriptEnabled": True, "OSAScriptingDefinition": "Rebrab.sdef",
        "NSCalendarsFullAccessUsageDescription": "Calendar events",
        "NSLocationUsageDescription": "Weather here",
        "NSLocationWhenInUseUsageDescription": "Weather here",
        "NSBluetoothAlwaysUsageDescription": "Trigger choice",
        "NSAppleEventsUsageDescription": "A selected widget action",
        "NSLocalNetworkUsageDescription": "A selected web request",
        "ThawRepositoryURL": "https://github.com/amanthanvi/rebrab",
    }


class AuditTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.app = self.root / "Rebrab.app"
        self.app.mkdir(mode=0o755)

    def test_dirty_or_unrelated_revision(self):
        def check(info):
            return audit.check_version(info, "1.0.0", "2", "abc123abc123" + "0" * 28)
        self.assertEqual(check(release_info()), audit.APP_ID)
        for key, value in [
            ("GitCommitSHA", "abc123abc123-dirty"), ("GitCommitSHA", "a"),
            ("NSCalendarsFullAccessUsageDescription", ""), ("NSLocationUsageDescription", None),
            ("NSAppleScriptEnabled", False), ("OSAScriptingDefinition", "Other.sdef"),
            ("NSBluetoothAlwaysUsageDescription", "$(UNSET)"),
            ("GitCommitSHA", "abc123abc124"), ("CFBundleVersion", "1"),
            ("CFBundleIdentifier", audit.APP_ID + "-test"), ("LSMinimumSystemVersion", "27.0"),
            ("RebrabAppGroup", audit.GROUP + ".dev"), ("SUFeedURL", "https://example.com"),
            ("ThawRepositoryURL", "https://example.com/other"),
            ("CFBundleURLTypes", [{"CFBundleURLSchemes": ["rebrab", "rebrab-test"]}]),
        ]:
            with self.subTest(key=key), self.assertRaises(audit.ReleaseError):
                check({**release_info(), key: value})

    def test_untracked_source_stops_packaging(self):
        with patch.object(audit, "git", return_value="?? unknown.swift"), self.assertRaises(audit.ReleaseError):
            audit.source_revision()

    def test_least_privilege(self):
        audit.check_entitlements("RebrabAXHelper", {})
        audit.check_entitlements(audit.APP_ID + ".module.triggers",
                                 {"com.apple.security.personal-information.location": True})
        for value in ({"com.apple.security.get-task-allow": True}, {"com.apple.security.cs.disable-library-validation": True}):
            with self.assertRaises(audit.ReleaseError):
                audit.check_entitlements("RebrabAXHelper", value)
        with self.assertRaises(audit.ReleaseError):
            audit.check_entitlements(audit.APP_ID, {})

    def test_nested_ids_and_timestamp_checked(self):
        desc = (f"Identifier=RebrabAXHelper\nTeamIdentifier={audit.TEAM}\n"
                "Authority=Developer ID Application: Example\nTimestamp=now\nCodeDirectory flags=0x10000(runtime)\n")
        with patch.object(audit, "run", side_effect=[b"", desc.encode(), plistlib.dumps({}), b"arm64\n"]) as calls:
            self.assertEqual(audit.check_signature(Path("helper")), "RebrabAXHelper")
            self.assertIn("=" + audit.REQUIREMENT, calls.call_args_list[0].args)
        for rejected in (desc.replace(audit.TEAM, "OTHER"), desc.replace("Timestamp=", "SignedTime="),
                         desc.replace("runtime", "adhoc"), desc.replace("Developer ID", "Apple Development")):
            with self.subTest(description=rejected), patch.object(audit, "run", side_effect=[b"", rejected.encode()]):
                with self.assertRaises(audit.ReleaseError):
                    audit.check_signature(Path("helper"))

    def test_modes_and_macho_inventory(self):
        path = self.app / "file"
        path.write_bytes(b"data")
        path.chmod(0o644)
        self.assertFalse(audit.check_file(path, self.app))
        path.chmod(0o755)
        with self.assertRaises(audit.ReleaseError):
            audit.check_file(path, self.app)
        path.write_bytes(bytes.fromhex("cffaedfe") + b"code")
        self.assertTrue(audit.check_file(path, self.app))
        path.chmod(0o644)
        with self.assertRaises(audit.ReleaseError):
            audit.check_file(path, self.app)

    def test_private_path_detection(self):
        path = self.app / "icon"
        for value in [str(Path.home()), str(audit.ROOT), "/var/folders/example", "/Library/Developer/Xcode/DerivedData/app"]:
            path.write_bytes(b"prefix\0" + value.encode() + b"/test")
            path.chmod(0o644)
            with self.assertRaises(audit.ReleaseError):
                audit.check_file(path, self.app)

    def test_symlink_boundaries(self):
        target = self.app / "resource"
        target.touch()
        outside = self.root / "outside"
        outside.touch()
        link = self.app / "link"
        for destination in (target, "../outside", "nonexistent", "link"):
            link.symlink_to(destination)
            with self.assertRaises(audit.ReleaseError):
                audit.check_file(link, self.app)
            link.unlink()
        link.symlink_to(target.name)
        self.assertFalse(audit.check_file(link, self.app))

    def make_frameworks(self):
        (self.app / "Contents/Helpers").mkdir(parents=True)
        (self.app / "Contents/Helpers/rebrab-agent-hook").touch()
        (self.app / "Contents/Frameworks/MediaRemoteAdapter.framework").mkdir(parents=True)
        self.assertEqual(len(audit.ARCHIVE_METADATA), 6)
        frameworks = []
        for name in ("ThawAXCore", "AgentHookProtocol"):
            framework = self.app / "Contents/Frameworks" / (name + ".framework")
            frameworks.append(framework)
            (framework / "Versions/A/Modules" / (name + ".swiftmodule")).mkdir(parents=True)
            (framework / "Versions/Current").symlink_to("A")
            (framework / "Modules").symlink_to("Versions/Current/Modules")
        for name in audit.ARCHIVE_METADATA:
            file = self.app / name
            file.write_bytes(b"module metadata")
            file.chmod(0o644)
            self.assertFalse(audit.check_file(file, self.app, archived=True))
            with self.assertRaises(audit.ReleaseError):
                audit.check_file(file, self.app)
        audit.check_compiler_modules(self.app, archived=True)
        with self.assertRaises(audit.ReleaseError):
            audit.check_compiler_modules(self.app, archived=False)
        return frameworks

    def test_strip_staged_compiler_metadata_and_sign_inside_out(self):
        frameworks = self.make_frameworks()
        with patch.object(distribute, "run") as sign:
            distribute.prepare_distribution(self.app, "certificate")
            self.assertEqual([call.args[-1] for call in sign.call_args_list], [*frameworks, self.app])
            for call in sign.call_args_list:
                self.assertIn("runtime", call.args)
                self.assertIn("--timestamp", call.args)
                self.assertIn("--preserve-metadata=identifier,entitlements,requirements", call.args)
        for framework in frameworks:
            self.assertFalse((framework / "Versions/A/Modules").exists())
            self.assertFalse((framework / "Modules").is_symlink())
        self.assertTrue((self.app / "Contents/Helpers/rebrab-agent-hook").is_file())
        self.assertTrue((self.app / "Contents/Frameworks/MediaRemoteAdapter.framework").is_dir())
        audit.check_compiler_modules(self.app, archived=False)

    def test_module_metadata_cannot_be_executable_missing_or_redirected(self):
        frameworks = self.make_frameworks()
        file = frameworks[-1] / "Versions/A/Modules/AgentHookProtocol.swiftmodule/arm64-apple-macos.abi.json"
        for action in ("executable", "missing", "redirected"):
            with self.subTest(action=action), patch.object(distribute, "run") as sign:
                if action == "executable":
                    file.chmod(0o755)
                elif action == "missing":
                    file.unlink()
                else:
                    file.symlink_to("arm64-apple-macos.swiftdoc")
                with self.assertRaises(audit.ReleaseError):
                    distribute.prepare_distribution(self.app, "certificate")
                sign.assert_not_called()
                self.assertTrue((frameworks[0] / "Modules").is_dir())

    def test_module_parent_must_be_the_reviewed_directory(self):
        framework = self.make_frameworks()[-1]
        original = framework / "Versions/A"
        outside = self.root / "unrelated"
        original.rename(outside)
        original.symlink_to(outside)
        with patch.object(distribute, "run") as sign, self.assertRaises(audit.ReleaseError):
            distribute.prepare_distribution(self.app, "certificate")
        sign.assert_not_called()
        self.assertEqual(len(list((outside / "Modules/AgentHookProtocol.swiftmodule").iterdir())), 3)

    def test_other_compiler_files_never_enter_the_archive(self):
        for extension in ("swiftmodule", "swiftdoc", "abi.json", "swiftinterface"):
            path = self.app / ("extra." + extension)
            path.write_bytes(b"metadata")
            path.chmod(0o644)
            with self.subTest(extension=extension), self.assertRaises(audit.ReleaseError):
                audit.check_file(path, self.app, archived=True)

    def test_directly_invoked_helpers_find_their_own_frameworks(self):
        for helper, (name, identifier) in audit.HELPER_FRAMEWORKS.items():
            path = self.app / "Contents/Helpers" / helper
            relative = f"{name}.framework/Versions/A/{name}"
            binary = self.app / "Contents/Frameworks" / relative
            images = {path: helper, binary: identifier}
            listing = f"helper:\n\t@rpath/{relative} (compatibility version 1)\n".encode()
            valid = b"cmd LC_RPATH\n cmdsize 48\n path @executable_path/../Frameworks (offset 12)\n"
            with patch.object(audit, "run", side_effect=[listing, valid, b"framework:\n"]):
                audit.check_linkage(self.app, images)
            for commands in (b"", valid.replace(b"../Frameworks", b"../../Frameworks"), valid + valid):
                with self.subTest(helper=helper, commands=commands), \
                        patch.object(audit, "run", side_effect=[listing, commands]), \
                        self.assertRaisesRegex(audit.ReleaseError, "search path"):
                    audit.check_linkage(self.app, images)
            with patch.object(audit, "run", return_value=listing), self.assertRaises(audit.ReleaseError):
                audit.check_linkage(self.app, {path: helper, binary: "unreviewed"})

    def test_only_the_reviewed_adapter_and_dictionary_can_ship(self):
        script = self.app / audit.EXECUTABLE_RESOURCE
        dictionary = self.app / "Contents/Resources/Rebrab.sdef"
        adapter = script.parent.parent / "MediaRemoteAdapter"
        for resource, source in (
            (script, "packages/NotchNowPlaying/Adapter/mediaremote-adapter/bin/mediaremote-adapter.pl"),
            (dictionary, "Thaw/Resources/Rebrab.sdef"),
        ):
            resource.parent.mkdir(parents=True, exist_ok=True)
            resource.write_bytes((audit.ROOT / source).read_bytes())
        images = {adapter: audit.APP_ID + ".MediaRemoteAdapter"}
        audit.check_resources(self.app, images)
        with self.assertRaises(audit.ReleaseError):
            audit.check_resources(self.app, {})
        for resource in (script, dictionary):
            original = resource.read_bytes()
            resource.write_bytes(b"other")
            with self.assertRaises(audit.ReleaseError):
                audit.check_resources(self.app, images)
            resource.write_bytes(original)

    def test_unknown_metadata_prevents_signing(self):
        modules = self.make_frameworks()[-1] / "Versions/A/Modules"
        (modules / "unexpected").touch()
        with patch.object(distribute, "run") as sign, self.assertRaises(audit.ReleaseError):
            distribute.prepare_distribution(self.app, "certificate")
        sign.assert_not_called()
        self.assertTrue(all((self.app / path).is_file() for path in audit.ARCHIVE_METADATA))

    def test_removed_and_external_libraries_cannot_be_linked(self):
        image = self.app / "Contents/MacOS/Rebrab"
        for dependency in ("@rpath/MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter",
                           "@rpath/../../unreviewed", "/tmp/dylib"):
            with patch.object(audit, "run", return_value=f"Rebrab:\n\t{dependency} (compatibility version 1)\n".encode()):
                with self.assertRaises(audit.ReleaseError):
                    audit.check_linkage(self.app, {image: audit.APP_ID})

    def test_require_explicit_notary_acceptance(self):
        distribute.check_acceptance(b'{"status":"Accepted"}')
        for data in (b'{"status":"In Progress"}', b'{"status":"Invalid"}', b'{}', b'null', b"INVALID"):
            with self.assertRaises(audit.ReleaseError):
                distribute.check_acceptance(data)

    def test_disk_detaches_even_when_app_audit_fails(self):
        disk = self.root / "release.dmg"
        disk.touch()
        commands = []

        def run(label, *args, **kwargs):
            commands.append(label)
            if label == "Mount distribution disk":
                self.assertTrue({"-nobrowse", "-readonly", "-noautoopen"} <= set(args))
                mount = args[-2]
                (mount / "Applications").symlink_to("/Applications")
                (mount / "Rebrab.app").mkdir()
            elif label == "Detach distribution disk":
                (args[-1] / "Applications").unlink()
                (args[-1] / "Rebrab.app").rmdir()
            return b""

        with patch.object(audit, "check_signature", return_value=audit.DISK_ID), patch.object(audit, "run", run), \
                patch.object(audit, "verify_app", side_effect=audit.ReleaseError("refused")), \
                self.assertRaisesRegex(audit.ReleaseError, "refused"):
            audit.verify_disk(disk, "1.0.0", "2", "0" * 40)
        self.assertEqual(commands[-1], "Detach distribution disk")


if __name__ == "__main__":
    unittest.main()
