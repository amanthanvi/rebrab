#!/usr/bin/env python3
"""Check dependency notice coverage and, optionally, built app resources."""

import argparse
import hashlib
import json
from pathlib import Path


# Update the reviewed notice and source revision together when a pin changes.
NOTICE_PINS = {
    "compactslider": ("52a01bd09156152881c53ba235c862e3bf5690b1", "CompactSlider - https://github.com/buh/CompactSlider"),
    "swift-algorithms": ("87e50f483c54e6efd60e885f7f5aa946cee68023", "swift-algorithms 1.2.1"),
    "swift-async-algorithms": ("13713a4ffdee8abd929f92568ee9462a46ae26e0", "swift-async-algorithms 1.1.7"),
    "swift-collections": ("1fafba0208bc3daf47ecd707fc41d2f40c4337e7", "swift-collections 1.7.7"),
    "swift-numerics": ("0c0290ff6b24942dadb83a929ffaaa1481df04a2", "swift-numerics 1.1.1"),
    "swift-subprocess": ("dbe21bd7dfd4ffef8c32588918542a8abfa1b54c", "swift-subprocess 1.0.2"),
    "swift-system": ("640e5755b5826f4437eaeedd366fd776737db62c", "swift-system 1.9.0"),
    "thawui": ("53109139722586f209faa70738d2695e62d6f2f8", "ThawUI 1.5.3"),
}

# Whitespace-normalized terms from swift-algorithms' pinned LICENSE.txt,
# whose terms also match the other pinned Swift packages that ship them.
LEGAL_TEXT = {
    "Apache License, Version 2.0": "0ffddef9e48f8a09aed5caf2d44f7ba1c1be2d9b8e0a6f693b1635b2d5566645",
    "Runtime Library Exception to the Apache 2.0 License": "804499f7f9b10e9b90df3fa75a13d0f811d67a1bb72b35cb90c548e8d2c2b445",
}
RTF_HEADING = r"\f0\b "


def legal_section(document: str, heading: str) -> str:
    """Read the plain-text license paragraphs in the checked-in RTF."""
    _, found, section = document.partition(f"{RTF_HEADING}{heading}\n" + r"\f1\b0 " + "\\\n")
    if not found:
        return ""
    lines = []
    for line in section.splitlines():
        if line.startswith((r"\f0", "}")):
            break
        text = line.removesuffix("\\")
        if text == line or "\\" in text or "{" in text or "}" in text:
            return ""
        lines.append(text)
    return " ".join(" ".join(lines).split())


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", nargs="?", type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    resolved = root / "Thaw.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
    acknowledgements = root / "Thaw/Resources/Acknowledgements.rtf"
    document = acknowledgements.read_text()
    failures = []

    notice = (root / "NOTICE").read_text()
    for pin in json.loads(resolved.read_text())["pins"]:
        name = pin["identity"]
        expected = NOTICE_PINS.get(name)
        if expected is None or pin["state"]["revision"] != expected[0]:
            failures.append(f"no reviewed notice for the current pin of {name}")
            continue
        heading = expected[1]
        if name == "thawui":
            covered = heading in notice
        else:
            covered = f"{RTF_HEADING}{heading}\n" in document
        if not covered:
            failures.append(f"missing acknowledgement for the current pin of {name}")

    for heading, expected_hash in LEGAL_TEXT.items():
        contents = legal_section(document, heading)
        if hashlib.sha256(contents.encode()).hexdigest() != expected_hash:
            failures.append(f"missing or changed text for {heading}")

    if args.app:
        resources = args.app / "Contents/Resources"
        for source in (root / "LICENSE", root / "NOTICE", root / "CHANGELOG.md", acknowledgements):
            bundled = resources / source.name
            if not bundled.is_file() or bundled.read_bytes() != source.read_bytes():
                failures.append(f"{source.name} is missing from the bundle or differs from source")

    for failure in failures:
        print(f"check-bundled-notices: {failure}")
    if not failures:
        print("check-bundled-notices: dependency notices, license terms and requested bundle resources verified")
    return int(bool(failures))


if __name__ == "__main__":
    raise SystemExit(main())
