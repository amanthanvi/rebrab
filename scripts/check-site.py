#!/usr/bin/env python3
"""Check the static Rebrab site and optionally stage its reviewed files for Pages.

Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import argparse
from collections import Counter
from html.parser import HTMLParser
from pathlib import Path
import re
import shutil
import sys

ROOT = Path(__file__).resolve().parents[1]
SITE = ROOT / "site"
HOME = "https://amanthanvi.github.io/rebrab-macos/"
GITHUB = "https://github.com/amanthanvi/rebrab-macos"
ASSETS = {"index.html", "styles.css", "site.js", "favicon.svg", "app-icon.png", "rebrab.jpg", "valley.webp"}


def require(condition, description):
    if not condition:
        raise ValueError(description)


class Page(HTMLParser):
    def __init__(self):
        super().__init__()
        self.ids = set()
        self.references = set()
        self.assets = set()
        self.links = Counter()
        self.meta = {}
        self.canonical = None

    def handle_starttag(self, tag, attributes):
        attrs = dict(attributes)
        require(tag not in {"style", "iframe", "frame", "object", "embed", "base", "form", "video", "audio", "image"},
                f"Unexpected element {tag}")
        require(not any(k.startswith("on") or k in {"style", "srcset", "srcdoc", "ping"} for k in attrs),
                f"Inline code or unreviewed resource in {tag}")
        if "id" in attrs:
            require(attrs["id"] not in self.ids, "Duplicate id")
            self.ids.add(attrs["id"])
        for key in ("for", "aria-labelledby", "aria-describedby", "aria-controls"):
            self.references.update(attrs.get(key, "").split())
        if tag == "meta":
            self.meta[attrs.get("name") or attrs.get("property") or attrs.get("http-equiv")] = attrs.get("content")
        if tag == "script":
            require(attrs.get("src") == "site.js" and "defer" in attrs, "Use only the deferred site script")
        if tag == "img":
            require("alt" in attrs, "An image needs alt text")
        if "src" in attrs:
            self.assets.add(attrs["src"])
        if "href" in attrs:
            href = attrs["href"]
            if href.startswith("#"):
                self.references.add(href[1:])
            elif tag == "a":
                self.links[href] += 1
            elif tag == "link" and attrs.get("rel") == "canonical":
                self.canonical = href
            else:
                self.assets.add(href)


def review():
    for name in ASSETS:
        path = SITE / name
        require(path.is_file() and not path.is_symlink() and path.stat().st_size > 0, f"Missing asset {name}")
    size = sum((SITE / name).stat().st_size for name in ASSETS)
    require(size < 300_000, "The site exceeds its 300 KB budget")
    page = Page()
    html = (SITE / "index.html").read_text(encoding="utf-8")
    page.feed(html)
    page.close()
    require(page.references <= page.ids, f"Missing targets {sorted(page.references - page.ids)}")
    require(page.canonical == page.meta.get("og:url") == HOME, "Wrong canonical URL")
    require(page.meta.get("og:image") == HOME + "rebrab.jpg" and page.meta.get("og:image:alt"),
            "Update the social card and its alternative text")
    require(page.meta.get("description") == page.meta.get("og:description") and page.meta.get("description"),
            "Missing or inconsistent description")
    require(page.meta.get("referrer") == "no-referrer", "Do not send a referrer")
    require(page.meta.get("Content-Security-Policy") ==
            "default-src 'none'; style-src 'self'; script-src 'self'; img-src 'self'; base-uri 'none'; form-action 'none'",
            "Unexpected content security policy")
    require(page.assets == {"site.js", "styles.css", "app-icon.png", "favicon.svg"}, "Use the reviewed local files")
    css = (SITE / "styles.css").read_text(encoding="utf-8")
    require("@import" not in css and re.findall(r"url\(([^)]+)\)", css) == ['"valley.webp"'],
            "Review CSS assets before publishing")
    require(not re.search(r"<(?:script|foreignObject)\b|\bhref\s*=|\bon\w+\s*=", (SITE / "favicon.svg").read_text(), re.I),
            "Review the favicon for active content")

    versions = set(re.findall(r"\bMARKETING_VERSION = (\d+\.\d+\.\d+);",
                              (ROOT / "Thaw.xcodeproj/project.pbxproj").read_text()))
    version = re.search(r"^## \[(\d+\.\d+\.\d+)\]", (ROOT / "CHANGELOG.md").read_text(), re.M).group(1)
    require(version in versions and "Version " + version + " for macOS 27.2" in html, "Release version mismatch")
    release = GITHUB + "/releases"
    download = f"{release}/download/v{version}/Rebrab-{version}"
    expected = {download + ".dmg": 2, download + "-source.tar.gz": 1, f"{release}/tag/v{version}": 1}
    require(all(page.links[url] == count for url, count in expected.items()), "Missing release downloads or notes")
    for url in page.links:
        if url.startswith(GITHUB + "/blob/main/"):
            path, _, fragment = url.removeprefix(GITHUB + "/blob/main/").partition("#")
            target = (ROOT / path).resolve()
            require(ROOT in target.parents and target.is_file(), f"Broken documentation link {path}")
            if fragment:
                headings = re.findall(r"^#+ (.+)$", target.read_text(), re.M)
                slugs = {re.sub(r"[^\w -]", "", h.lower()).replace(" ", "-") for h in headings}
                require(fragment in slugs, f"Missing heading in {path}")
        else:
            require(url in expected or url in {GITHUB, release, GITHUB + "/issues", "https://github.com/thaw-app/Thaw",
                                               "https://github.com/jordanbaird/Ice"}, "Unreviewed outgoing link")
    print(f"Verified Rebrab {version}, {len(ASSETS)} assets ({size:,} bytes), local targets and release links.")
    return version


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stage", type=Path, help="copy only reviewed files into a new directory")
    args = parser.parse_args()
    try:
        review()
        if args.stage:
            args.stage.mkdir()
            for name in sorted(ASSETS):
                shutil.copyfile(SITE / name, args.stage / name)
    except (OSError, ValueError, AttributeError) as error:
        print("check-site:", str(error) if isinstance(error, ValueError) else type(error).__name__, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
