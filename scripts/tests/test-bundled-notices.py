#!/usr/bin/env python3
"""Fixtures for dependency coverage and legal text embedded in acknowledgements."""

import json
import shutil
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[2]
CHECK = Path("scripts/check-bundled-notices.py")
PINS = Path("Thaw.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
RTF = Path("Thaw/Resources/Acknowledgements.rtf")

with TemporaryDirectory() as directory:
    fixture = Path(directory)
    for relative in (CHECK, PINS, RTF, Path("LICENSE"), Path("NOTICE")):
        destination = fixture / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / relative, destination)

    def rejects(expected: str) -> None:
        result = subprocess.run([sys.executable, str(fixture / CHECK)], capture_output=True, text=True)
        if result.returncode != 1 or expected not in result.stdout:
            sys.exit(f"expected rejection mentioning {expected}, got exit {result.returncode}")

    pins_file = fixture / PINS
    original_pins = pins_file.read_text()
    data = json.loads(original_pins)
    data["pins"].append({"identity": "misc-package", "state": {"revision": "example", "version": "1.0.0"}})
    pins_file.write_text(json.dumps(data))
    rejects("no reviewed notice for the current pin of misc-package")
    pins_file.write_text(original_pins)

    document = fixture / RTF
    original = document.read_text()
    for target, diagnostic in (
        ("CompactSlider - https://github.com/buh/CompactSlider", "current pin of compactslider"),
        ("TERMS AND CONDITIONS FOR USE", "Apache License, Version 2.0"),
        ("As an exception, if you use this Software", "Runtime Library Exception"),
    ):
        document.write_text(original.replace(target, "omitted", 1))
        rejects(diagnostic)
    document.write_text(original)

    subprocess.run([sys.executable, str(fixture / CHECK)], check=True)
    print("bundled notice coverage and legal text fixtures passed")
