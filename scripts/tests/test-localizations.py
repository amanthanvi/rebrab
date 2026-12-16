#!/usr/bin/env python3
# Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""Offline checks for catalog and packaged resource validation."""

import json
from pathlib import Path
import plistlib
import runpy
import tempfile
import unittest


audit = runpy.run_path(str(Path(__file__).resolve().parents[1] / "check-localizations.py"))
Invalid = audit["Invalid"]


def unit(value):
    return {"stringUnit": {"value": value, "state": "translated"}}


class IntentMetadataTests(unittest.TestCase):
    def setUp(self):
        self.rows = {key: {"localizations": {"en": {"stringSet": {"values": [key, "Second phrase"]}}}}
                     for key in audit["SHORTCUTS"].values()}
        self.expected = audit["shortcut_phrases"](self.rows)
        self.registrations = [{"actionIdentifier": name, "phraseTemplates": [{"key": v} for v in values]}
                              for name, values in self.expected.items()]
        self.actions = {
            name: {"isDiscoverable": name not in audit["SNIPPET_ACTIONS"], "authenticationPolicy": 1}
            for name in set(self.expected) | audit["EXTRA_ACTIONS"] | audit["SNIPPET_ACTIONS"]
        }
        self.actions["ThawFocusFilter"] = {"isDiscoverable": True,
                                           "parameters": [{"name": "profile"}, {"name": "quietsNotch"}]}

    def check(self):
        audit["check_intents"]({"actions": self.actions, "autoShortcuts": self.registrations}, self.expected)

    def test_release_focus_switch(self):
        self.check()
        self.actions["ThawFocusFilter"]["parameters"].pop()
        with self.assertRaisesRegex(Invalid, "Focus filter"):
            self.check()

    def test_stale_catalog(self):
        self.rows[next(iter(self.rows))]["extractionState"] = "stale"
        with self.assertRaisesRegex(Invalid, "catalog entries"):
            audit["shortcut_phrases"](self.rows)

    def test_missing_and_duplicate_shortcut(self):
        self.registrations.pop()
        with self.assertRaisesRegex(Invalid, "App Shortcut"):
            self.check()
        self.registrations.append(self.registrations[0])
        with self.assertRaisesRegex(Invalid, "App Shortcut"):
            self.check()

    def test_swapped_or_stale_phrase(self):
        first, second = self.registrations[:2]
        first["phraseTemplates"] = second["phraseTemplates"]
        with self.assertRaisesRegex(Invalid, "misassigned Siri"):
            self.check()
        first["phraseTemplates"] = [{"key": self.expected[first["actionIdentifier"]][0]}]
        with self.assertRaisesRegex(Invalid, "Stale"):
            self.check()

    def test_authentication_and_discovery(self):
        for name in ("ListMenuBarProfilesIntent", "ShowMenuBarItemIntent", "RevealMenuBarItemIntent"):
            with self.subTest(name=name):
                action = self.actions[name]
                action["authenticationPolicy"] = 0
                with self.assertRaisesRegex(Invalid, "authentication"):
                    self.check()
                action["authenticationPolicy"] = 1
                action["isDiscoverable"] = not action["isDiscoverable"]
                with self.assertRaisesRegex(Invalid, "discoverability"):
                    self.check()
                action["isDiscoverable"] = not action["isDiscoverable"]


class LocalizationTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.bundle = Path(folder.name)
        self.catalog = self.bundle / "Localizable.xcstrings"
        self.key = "Open %1$@ in %2$lld seconds"
        self.value = "In %2$lld Sekunden %1$@ öffnen"
        self.table = {self.key: self.value}
        self.row = {"localizations": {lang: unit(self.value) for lang in audit["LANGUAGES"]}}
        self.write_catalog()
        for language in audit["LANGUAGES"]:
            path = self.compiled(language)
            path.parent.mkdir(parents=True)
            path.write_bytes(plistlib.dumps(self.table, fmt=plistlib.FMT_BINARY))

    def write_catalog(self):
        self.catalog.write_text(json.dumps({"sourceLanguage": "en", "strings": {self.key: self.row}}))
        audit["strings"].cache_clear()

    def compiled(self, language="de"):
        return self.bundle / "Resources" / (language + ".lproj") / "Localizable.strings"

    def check(self):
        audit["check_catalog"](self.catalog, self.bundle)

    def test_missing_and_stale(self):
        self.check()
        self.compiled().unlink()
        with self.assertRaisesRegex(Invalid, "Missing or linked"):
            self.check()
        self.compiled().write_bytes(plistlib.dumps({self.key: "Older translation"}))
        with self.assertRaisesRegex(Invalid, "missing or stale"):
            self.check()

    def test_xml_utf16(self):
        xml = plistlib.dumps(self.table).decode("utf-8").replace("UTF-8", "UTF-16")
        self.compiled().write_bytes(xml.encode("utf-16"))
        self.check()

    def test_placeholder_types_and_missing_languages(self):
        self.row["localizations"]["de"] = unit("In %2$@ Sekunden %1$lld öffnen")
        self.write_catalog()
        with self.assertRaisesRegex(Invalid, "format argument"):
            self.check()
        del self.row["localizations"]["de"]
        self.write_catalog()
        with self.assertRaisesRegex(Invalid, "missing translation"):
            self.check()

    def test_nested_plural(self):
        row = {"substitutions": {"items": {"variations": {"plural": {"other": unit("%1$lld Einträge")}}}}}
        compiled = {"NSStringLocalizedFormatKey": "%1$#@items@",
                    "items": {"NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "other": "%1$lld Einträge"}}
        audit["check_plural"](row, compiled, "nested")
        del compiled["items"]["other"]
        with self.assertRaisesRegex(Invalid, "stale other"):
            audit["check_plural"](row, compiled, "nested")

    def test_nested_argument_expansion(self):
        row = unit("%#@items@ for %2$@")
        row["substitutions"] = {"items": {"argNum": 1, "formatSpecifier": "lld",
                                         "variations": {"plural": {"other": unit("%arg items")}}}}
        compiled = {"NSStringLocalizedFormatKey": "%1$#@items@ for %2$@",
                    "items": {"NSStringFormatSpecTypeKey": "NSStringPluralRuleType",
                              "NSStringFormatValueTypeKey": "lld", "other": "%1$lld items"}}
        audit["check_plural"](row, compiled, "numbered")
        compiled["items"]["other"] = "%2$lld items"
        with self.assertRaisesRegex(Invalid, "stale other"):
            audit["check_plural"](row, compiled, "numbered")
        compiled["items"]["other"] = "%1$lld items"
        compiled["NSStringLocalizedFormatKey"] = "%1$#@items@"
        with self.assertRaisesRegex(Invalid, "stale plural sentence"):
            audit["check_plural"](row, compiled, "numbered")

    def test_siri_parameters(self):
        english = {"stringSet": {"values": ["Apply ${profile} in ${applicationName}"]}}
        german = {"stringSet": {"values": ["In ${applicationName} ${profile} anwenden"]}}
        audit["check_phrases"](english, german, None, "Apply", "test")
        with self.assertRaisesRegex(Invalid, "stale Siri"):
            audit["check_phrases"](english, german, {}, "Apply", "test")
        german["stringSet"]["values"] = ["In ${applicationName} anwenden"]
        with self.assertRaisesRegex(Invalid, "changed Siri"):
            audit["check_phrases"](english, german, None, "Apply", "test")


if __name__ == "__main__":
    unittest.main()
