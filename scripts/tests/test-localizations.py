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
