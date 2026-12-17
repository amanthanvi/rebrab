#!/usr/bin/env python3
"""Check the static Rebrab site and optionally stage its reviewed files for publication.

Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import argparse
from collections import Counter
from hashlib import sha256
from html.parser import HTMLParser
from http.client import HTTPException, HTTPSConnection
import json
from pathlib import Path
import re
import shutil
import sys
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
SITE = ROOT / "site"
HOME = "https://rebrab.app/"
DOMAIN = urlsplit(HOME).hostname
GITHUB = "https://github.com/amanthanvi/rebrab"
FILM = "rebrab.mp4"
PORTRAIT = "rebrab-portrait.mp4"
# Pin both camera angles. Review picture, soundtrack and provenance before changing either digest.
FILM_SHA256 = {
    FILM: "328f7551edbdb042a945010f6108d240ecfcd01f60ca49b156d7ae45c29d991b",
    PORTRAIT: "fd7aacb324662dee4800d5da68a149e7b9e9f15c0f07ac702e11f444c0d5d07d",
}
ASSETS = {
    "index.html", "styles.css", "site.js", "favicon.svg", "app-icon.png", "rebrab.jpg",
    "coast.webp", "geist-latin.woff2", "geist-OFL.txt", *FILM_SHA256,
}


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
        self.video_count = 0
        self.film_links = 0
        self.fallback_links = 0

    def handle_starttag(self, tag, attributes):
        attrs = dict(attributes)
        require(len(attributes) == len(attrs), f"Duplicate attribute in {tag}")
        require(tag not in {"style", "iframe", "frame", "object", "embed", "base", "form", "audio", "image", "source", "track"},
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
        if tag == "video":
            self.video_count += 1
            require(set(attrs) == {"controls", "playsinline", "preload", "width", "height", "aria-label"}
                    and attrs["preload"] == "none" and attrs["aria-label"], "Load the video only on request")
        if "data-portrait" in attrs or attrs.get("id") == "film":
            require(tag == "a" and attrs.get("id") == "film" and attrs.get("href") == FILM
                    and attrs.get("data-portrait") == PORTRAIT, "Use the two reviewed camera angles")
            self.film_links += 1
        if "download" in attrs or "fallback" in attrs.get("class", "").split():
            require(tag == "a" and attrs.get("class") == "fallback" and attrs.get("href") == FILM
                    and attrs.get("download") == "Rebrab.mp4" and "hidden" in attrs, "Check the fallback download")
            self.fallback_links += 1
        if tag == "link" and attrs.get("rel") == "preload":
            require(attrs.get("as") == "font" and attrs.get("href") == "geist-latin.woff2", "Only preload the font")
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
    size = sum((SITE / name).stat().st_size for name in ASSETS - FILM_SHA256.keys())
    require(size < 300_000, "The page, license and social card exceed their 300 KB budget")
    for name, digest in FILM_SHA256.items():
        film = SITE / name
        require(film.stat().st_size <= 12_000_000 and sha256(film.read_bytes()).hexdigest() == digest,
                f"Review the launch film {name} and update its digest")
    require("SIL OPEN FONT LICENSE Version 1.1" in (SITE / "geist-OFL.txt").read_text(encoding="utf-8"),
            "Include the Geist font license")
    page = Page()
    html = (SITE / "index.html").read_text(encoding="utf-8")
    page.feed(html)
    page.close()
    require(page.video_count == page.film_links == page.fallback_links == 1 and page.links[FILM] == 2,
            "Include the video link and fallback")
    require(page.references <= page.ids, f"Missing targets {sorted(page.references - page.ids)}")
    require(page.canonical == page.meta.get("og:url") == HOME, "Wrong canonical URL")
    require(page.meta.get("og:image") == HOME + "rebrab.jpg" and page.meta.get("og:image:alt"),
            "Update the social card and its alternative text")
    require(page.meta.get("description") == page.meta.get("og:description") and page.meta.get("description"),
            "Missing or inconsistent description")
    require(page.meta.get("referrer") == "no-referrer", "Do not send a referrer")
    require(page.meta.get("Content-Security-Policy") ==
            "default-src 'none'; style-src 'self'; script-src 'self'; img-src 'self'; font-src 'self'; "
            "media-src 'self'; base-uri 'none'; form-action 'none'",
            "Unexpected content security policy")
    require(page.assets == {"site.js", "styles.css", "app-icon.png", "favicon.svg", "geist-latin.woff2"},
            "Use the reviewed local files")
    css = (SITE / "styles.css").read_text(encoding="utf-8")
    require("@import" not in css.lower() and re.findall(r"url\(([^)]+)\)", css, re.I) ==
            ['"geist-latin.woff2"', '"coast.webp"'],
            "Review CSS assets before publishing")
    require(not re.search(r"<(?:script|foreignObject)\b|\bhref\s*=|\bon\w+\s*=|url\(|@import", (SITE / "favicon.svg").read_text(), re.I),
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
        if url == FILM:
            continue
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
    biggest = max((SITE / name).stat().st_size for name in FILM_SHA256)
    print(f"Verified Rebrab {version}, {len(ASSETS)} assets ({size:,} bytes plus up to {biggest:,} on demand), "
          "local targets and release links.")
    return version


def stage_assets(directory):
    directory.mkdir()
    for name in sorted(ASSETS):
        shutil.copyfile(SITE / name, directory / name)


def stage_pages(directory):
    """Keep old media URLs working and send homepage visitors straight to HTTPS."""
    stage_assets(directory)
    index = directory / "index.html"
    # Reuse the reviewed CSP and social card, without loading the font, styles or demo.
    head, marker, _ = index.read_text(encoding="utf-8").partition('  <link rel="preload"')
    require(marker and '<link rel="canonical"' in head and 'property="og:image"' in head,
            "Keep the Pages redirect metadata before the preload links")
    index.write_text(head + f'''  <noscript><meta http-equiv="refresh" content="0;url={HOME}"></noscript>
  <script src="site.js"></script>
</head>
<body><a href="{HOME}">Continue to Rebrab</a></body>
</html>
''', encoding="utf-8")
    (directory / "site.js").write_text(
        f'location.replace("{HOME}" + location.search + location.hash);\n', encoding="utf-8")


def stage_worker(directory):
    """Stage an isolated Wrangler project. Only the assets subdirectory is served."""
    directory.mkdir()
    public = directory / "assets"
    stage_assets(public)
    shutil.copyfile(ROOT / "scripts/site/worker.mjs", directory / "worker.mjs")
    config = {
        "name": "rebrab-site",
        "main": "worker.mjs",
        "compatibility_date": "2026-06-01",
        "workers_dev": False,
        "preview_urls": False,
        "routes": [{"pattern": host, "custom_domain": True} for host in (DOMAIN, "www." + DOMAIN)],
        "assets": {"directory": "./assets", "binding": "ASSETS", "run_worker_first": True},
        "vars": {"MOVIE_SIZES": {"/" + name: (public / name).stat().st_size for name in FILM_SHA256}},
    }
    (directory / "wrangler.json").write_text(json.dumps(config, indent=2) + "\n", encoding="utf-8")


def check_live():
    """Use ordinary public HTTPS, without credentials, redirects or a local file interceptor."""
    site = HTTPSConnection(DOMAIN, timeout=30)
    www = HTTPSConnection("www." + DOMAIN, timeout=15)
    try:
        path = "/" + FILM + "?check=1"
        www.request("GET", path)
        redirect = www.getresponse()
        require(redirect.status in (301, 308) and redirect.getheader("Location") == HOME + path[1:],
                "www must redirect to the canonical domain and keep the path and query")
        for name in sorted(ASSETS):
            path = "/" if name == "index.html" else "/" + name
            expected = (SITE / name).read_bytes()
            site.request("GET", path)
            response = site.getresponse()
            require(response.status == 200 and response.read(len(expected) + 1) == expected,
                    f"The live copy of {name} differs from the reviewed file")
            require(not response.getheader("Set-Cookie"), f"Unexpected cookie on {name}")
            if name in FILM_SHA256:
                for start in (0, len(expected) // 2, len(expected) - 64):
                    span = f"{start}-{start + 63}"
                    site.request("GET", path, headers={"Range": "bytes=" + span})
                    partial = site.getresponse()
                    require(partial.status == 206 and partial.getheader("Content-Range") == f"bytes {span}/{len(expected)}"
                            and partial.read(65) == expected[start:start + 64], f"Bad byte range on {name}")
    finally:
        www.close()
        site.close()
    print(f"Verified {HOME}, the www redirect, all {len(ASSETS)} files and both movies' byte ranges.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    staging = parser.add_mutually_exclusive_group()
    staging.add_argument("--stage", type=Path, help="copy only reviewed files into a new directory")
    staging.add_argument("--stage-pages", type=Path, help="stage the HTTPS redirect and legacy media for GitHub Pages")
    staging.add_argument("--stage-worker", type=Path, help="stage a Cloudflare deployment in a new directory")
    staging.add_argument("--live", action="store_true", help="compare the public HTTPS site with this checkout")
    args = parser.parse_args()
    try:
        review()
        if args.stage:
            stage_assets(args.stage)
        elif args.stage_pages:
            stage_pages(args.stage_pages)
        elif args.stage_worker:
            stage_worker(args.stage_worker)
        elif args.live:
            check_live()
    except (OSError, HTTPException, ValueError, AttributeError) as error:
        print("check-site:", str(error) if isinstance(error, ValueError) else type(error).__name__, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
