#!/usr/bin/env python3
"""Validate the primary locales in the catalog and, optionally, the built app.

Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import argparse
from collections import Counter
from functools import lru_cache
import json
from pathlib import Path
import plistlib
import re
import sys
from xml.parsers.expat import ExpatError

ROOT = Path(__file__).resolve().parents[1]
LANGUAGES = ("de", "es", "fr", "ja", "pt-BR", "zh-Hans")
MODULES = {"automation": "Scripts", "widgets": "Widgets", "triggers": "Triggers"}
FORMAT = re.compile(r"%(?:(\d+)\$)?[-+#0]*\d*(?:\.\d+)?((?:hh|h|ll|l|q|z|t|j|L)?[@dDiuUxXoOfFeEgGcCsSaAp]|%)")
PARAMETER = re.compile(r"\$\{\w+\}")
# The first English phrase keys each shortcut's localized string set. Checking
# the binding too catches two otherwise valid phrases assigned to the wrong action.
SHORTCUTS = {
    "ShowHiddenItemsIntent": "Show hidden menu bar items in ${applicationName}",
    "ApplyProfileIntent": "Apply ${profile} profile in ${applicationName}",
    "ToggleHiddenSectionIntent": "Toggle hidden menu bar items in ${applicationName}",
    "ToggleSwapIntent": "Swap menu bar items in ${applicationName}",
    "ToggleZenModeIntent": "Toggle zen mode in ${applicationName}",
    "ActivateMenuBarItemIntent": "Open ${item} in ${applicationName}",
    "ShowMenuBarItemIntent": "Show ${item} with ${applicationName}",
    "ListMenuBarItemsIntent": "List menu bar items in ${applicationName}",
    "ListMenuBarProfilesIntent": "List my profiles in ${applicationName}",
    "OpenThawSettingsIntent": "Open ${applicationName} settings",
}
EXTRA_ACTIONS = {"ToggleAlwaysHiddenSectionIntent", "ToggleApplicationMenusIntent"}
SNIPPET_ACTIONS = {"HiddenMenuBarItemsSnippet", "RevealHiddenSectionIntent",
                   "ConcealHiddenSectionIntent", "RevealMenuBarItemIntent"}


class Invalid(ValueError):
    pass


def require(valid, message):
    if not valid:
        raise Invalid(message)


def arguments(value):
    """Account for translated phrases that change argument order with positional specifiers."""
    args = Counter()
    position = 0
    for match in FORMAT.finditer(value):
        index, kind = match.groups()
        if kind != "%":
            position += 1
            args[(int(index) if index else position, kind)] += 1
    return args


def has_words(value):
    return re.search("[a-zA-Z]{2}", FORMAT.sub("", value)) is not None


def read_table(path):
    require(path.is_file() and not path.is_symlink(), f"Missing or linked table in {path.parent.name}/{path.name}")
    data = path.read_bytes()
    # Xcode emits UTF-16 XML for some tables. xcstringstool emits binary plists in helper apps.
    if data.startswith((b"\xff\xfe", b"\xfe\xff")):
        data = re.sub("utf-16", "utf-8", data.decode("utf-16"), count=1, flags=re.I).encode("utf-8")
    table = plistlib.loads(data)
    require(isinstance(table, dict), f"Expected a dictionary in {path.name}")
    return table


def unit_value(entry):
    return entry.get("stringUnit", {}).get("value")


def check_plural(row, actual, label):
    """A nested substitution has a numbered argument. A plain plural uses 'value'."""
    substitutions = row.get("substitutions", {"value": row})
    if actual is not None:
        require(isinstance(actual, dict) and actual.get("NSStringLocalizedFormatKey"), f"{label} missing plural")
    template = unit_value(row)
    for name, substitution in substitutions.items():
        # Xcode numbers a nested substitution and expands %arg inside each form.
        index = substitution.get("argNum")
        specifier = substitution.get("formatSpecifier")
        if index is not None:
            require(isinstance(index, int) and index > 0 and specifier and template, f"{label} bad substitution")
            marker = f"%#@{name}@"
            require(marker in template, f"{label} missing substitution")
            template = template.replace(marker, f"%{index}$#@{name}@")
        forms = substitution["variations"]["plural"]
        require(forms.get("other"), f"{label} missing 'other' form")
        for form, text in forms.items():
            expected = unit_value(text)
            require(expected, f"{label} empty {form} form")
            if actual is not None:
                compiled = actual.get(name, {})
                require(compiled.get("NSStringFormatSpecTypeKey") == "NSStringPluralRuleType", f"{label} invalid plural")
                if index is not None:
                    require(compiled.get("NSStringFormatValueTypeKey") == specifier, f"{label} stale argument type")
                    expected = expected.replace("%arg", f"%{index}${specifier}")
                require(compiled.get(form) == expected, f"{label} stale {form} form")
    if actual is not None and template:
        require(actual["NSStringLocalizedFormatKey"] == template, f"{label} stale plural sentence")


def check_phrases(source, row, table, key, label):
    original = source["stringSet"]["values"]
    phrases = row["stringSet"]["values"]
    require(len(phrases) == len(original) == len(set(phrases)), f"{label} incomplete Siri phrases")
    for index, (english, localized) in enumerate(zip(original, phrases)):
        parameters = Counter(PARAMETER.findall(english))
        require(parameters["${applicationName}"] == 1, f"{label} missing application name")
        require(Counter(PARAMETER.findall(localized)) == parameters, f"{label} changed Siri parameters")
        if table is not None:
            require(table.get(f"#!SET#!_{key}[{index}]") == localized, f"{label} stale Siri phrase")


def shortcut_phrases(rows):
    active = {key: row["localizations"]["en"]["stringSet"]["values"]
              for key, row in rows.items() if row.get("extractionState") != "stale"}
    require(active.keys() == set(SHORTCUTS.values()), "Unexpected App Shortcuts catalog entries")
    require(all(values and values[0] == key for key, values in active.items()), "Invalid Siri phrase key")
    return {name: active[key] for name, key in SHORTCUTS.items()}


def check_intents(data, expected):
    """Read the actions macOS sees. Catalog compilation alone misses Release-only omissions."""
    actions = data["actions"]
    focus = actions.get("ThawFocusFilter", {})
    parameters = [p["name"] for p in focus.get("parameters", [])]
    require(focus.get("isDiscoverable") is True and sorted(parameters) == ["profile", "quietsNotch"],
            "Missing or incomplete Focus filter")
    registrations = data["autoShortcuts"]
    identifiers = [entry["actionIdentifier"] for entry in registrations]
    require(sorted(identifiers) == sorted(expected), "Missing, duplicate or unexpected App Shortcut")
    for entry in registrations:
        name = entry["actionIdentifier"]
        actual = [template["key"] for template in entry["phraseTemplates"]]
        require(actual == expected[name], f"Stale or misassigned Siri phrases for {name}")
    for name in sorted(set(expected) | EXTRA_ACTIONS | SNIPPET_ACTIONS):
        action = actions.get(name, {})
        require(action.get("isDiscoverable") is (name not in SNIPPET_ACTIONS),
                f"Missing action or wrong discoverability for {name}")
        # Xcode's extracted value for IntentAuthenticationPolicy.requiresAuthentication.
        require(action.get("authenticationPolicy") == 1, f"Missing authentication policy for {name}")


@lru_cache(maxsize=None)
def strings(path):
    source = json.loads(path.read_text(encoding="utf-8"))
    require(source["sourceLanguage"] == "en" and source["strings"], f"Invalid catalog {path.name}")
    return source["strings"]


def check_catalog(path, contents):
    rows = strings(path)
    for language in LANGUAGES:
        table = plurals = None
        if contents is not None:
            folder = contents / "Resources" / (language + ".lproj")
            table = read_table(folder / (path.stem + ".strings"))
        for key, entry in rows.items():
            if not entry.get("shouldTranslate", True) or entry.get("extractionState") == "stale":
                continue
            translations = entry.get("localizations", {})
            source = translations.get("en", {})
            english = unit_value(source) or key
            row = translations.get(language)
            label = f"{path.parent.name}/{path.name} {language} {key[:64]!r}"
            if row is None and not has_words(english) and path.stem == "Localizable" and not key.startswith("Weather.Compass."):
                continue  # punctuation, symbols and number-only templates use the development language
            require(row, f"{label} missing translation")
            if "stringSet" in source:
                check_phrases(source, row, table, key, label)
            elif "variations" in source or "substitutions" in source:
                if contents is not None and plurals is None:
                    plurals = read_table(folder / (path.stem + ".stringsdict"))
                check_plural(row, None if plurals is None else plurals.get(key, {}), label)
            else:
                value = unit_value(row)
                require(value or value == key == "", f"{label} empty translation")
                require(arguments(english) == arguments(value), f"{label} format argument mismatch")
                if table is not None:
                    require(table.get(key) == value, f"{label} missing or stale in {contents.parent.name}")
    if contents is not None and path.stem == "InfoPlist":
        info = read_table(contents / "Info.plist")
        original = read_table(contents / "Resources/en.lproj/InfoPlist.strings")
        prompts = {key for key in info if key.endswith("UsageDescription")}
        require(prompts == set(rows), f"Usage descriptions differ in {contents.parent.name}")
        for key in prompts:
            require(info[key] == original.get(key) == unit_value(rows[key]["localizations"]["en"]),
                    f"Permission prompt mismatch for {key}")


def check(app=None):
    base = app / "Contents" if app else None
    phrases = shortcut_phrases(strings(ROOT / "Thaw/Resources/AppShortcuts.xcstrings"))
    if base:
        metadata = base / "Resources/Metadata.appintents/extract.actionsdata"
        require(metadata.is_file() and not metadata.is_symlink(), "Missing or linked App Intents metadata")
        check_intents(json.loads(metadata.read_bytes()), phrases)
    modules = ROOT / "targets/Modules"
    sources = [(ROOT / "Thaw/Resources", base, ("Localizable", "InfoPlist", "AppShortcuts")),
               (ROOT / "targets/ThawControls", base / "PlugIns/ThawControls.appex/Contents" if base else None,
                ("Localizable",))]
    for module, name in MODULES.items():
        tables = ("Localizable",) if module == "automation" else ("Localizable", "InfoPlist")
        bundle = base / "Library/Modules" / (name + ".app") / "Contents" if base else None
        sources.append((modules / module, bundle, tables))
    extras = sorted((base / "Library/Extras").glob("*.app")) if base else [None]
    if base:
        require(len(extras) == 14, "Expected fourteen localized extra helpers")
    for extra in extras:
        sources.append((modules / "extras", extra / "Contents" if extra else None, ("Localizable",)))
    for directory, contents, names in sources:
        for name in names:
            check_catalog(directory / (name + ".xcstrings"), contents)
    print(f"Verified {len(LANGUAGES)} languages in {strings.cache_info().currsize} catalogs"
          + (f" and {len(sources)} bundles, {len(phrases)} App Shortcuts and the Focus filter." if app else "."))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", nargs="?", type=Path)
    try:
        check(parser.parse_args().app)
    except (OSError, KeyError, ValueError, TypeError, AttributeError, plistlib.InvalidFileException, ExpatError) as error:
        sys.exit("check-localizations: " + (str(error) if isinstance(error, Invalid) else type(error).__name__))
