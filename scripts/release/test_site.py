"""Regression checks for the public download page and its on-demand film.

Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import importlib.util
import json
import shutil
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("check_site", Path(__file__).resolve().parents[1] / "check-site.py")
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class SiteTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        self.site = Path(workspace.name) / "site"
        self.site.mkdir()
        for name in checker.ASSETS:
            shutil.copyfile(checker.SITE / name, self.site / name)
        change = patch.object(checker, "SITE", self.site)
        change.start()
        self.addCleanup(change.stop)

    def test_rejects_automatic_playback_and_unreviewed_resources(self):
        page = self.site / "index.html"
        source = page.read_text(encoding="utf-8")
        for original, replacement in [
            ("controls playsinline", "controls autoplay playsinline"),
            ('preload="none"', 'preload="metadata"'),
            ("controls playsinline", 'src="rebrab.mp4" controls playsinline'),
            ('href="rebrab.mp4"', 'href="other.mp4"'),
            ('data-portrait="rebrab-portrait.mp4"', ''),
            ('data-portrait="rebrab-portrait.mp4"', 'data-portrait="rebrab.mp4"'),
            ('data-portrait="rebrab-portrait.mp4"', 'data-portrait="https://example.com/draft.mp4"'),
            ('download="Rebrab.mp4"', 'download="draft.mp4"'),
            ('id="film"', 'id="other"'),
            ('<body>', '<body><a data-portrait="draft.mp4"></a>'),
            ('<body>', '<body><link rel="preload" as="video" href="rebrab-portrait.mp4">'),
            ("img-src 'self'", "img-src *"),
            ('role="status"', 'onload="alert(1)"'),
            ("<body>", "<body><iframe></iframe>"),
        ]:
            with self.subTest(change=replacement):
                self.assertIn(original, source)
                page.write_text(source.replace(original, replacement), encoding="utf-8")
                with self.assertRaises(ValueError):
                    checker.review()

    def test_rejects_changed_sound_or_picture(self):
        for name in checker.FILM_SHA256:
            with self.subTest(name=name):
                movie = self.site / name
                original = movie.read_bytes()
                movie.write_bytes(original + b"extra")
                with self.assertRaisesRegex(ValueError, "launch film " + name):
                    checker.review()
                movie.write_bytes(original)

    def test_rejects_symlink_even_if_bytes_match(self):
        film = self.site / checker.FILM
        copy = film.rename(self.site.parent / "outside.mp4")
        film.symlink_to(copy)
        with self.assertRaisesRegex(ValueError, "Missing asset"):
            checker.review()

    def test_stages_only_public_assets(self):
        (self.site / "unpublished.mp4").write_bytes(b"draft")
        destination = self.site.parent / "publish"
        with patch("sys.argv", ["check-site.py", "--stage", str(destination)]):
            self.assertEqual(checker.main(), 0)
        self.assertEqual({path.name for path in destination.iterdir()}, checker.ASSETS)
        self.assertEqual({path.name for path in destination.glob("*.mp4")}, {"rebrab.mp4", "rebrab-portrait.mp4"})

    def test_worker_serves_only_reviewed_assets_on_the_project_domains(self):
        (self.site / "private.txt").write_bytes(b"not for publication")
        destination = self.site.parent / "worker"
        with patch("sys.argv", ["check-site.py", "--stage-worker", str(destination)]):
            self.assertEqual(checker.main(), 0)
        config = json.loads((destination / "wrangler.json").read_text())
        self.assertEqual(config["routes"], [
            {"pattern": "rebrab.app", "custom_domain": True},
            {"pattern": "www.rebrab.app", "custom_domain": True},
        ])
        self.assertFalse(config["workers_dev"] or config["preview_urls"])
        self.assertTrue(config["assets"]["run_worker_first"])
        public = destination / config["assets"]["directory"]
        self.assertEqual({file.name for file in public.iterdir()}, checker.ASSETS)
        self.assertEqual((destination / config["main"]).read_bytes(),
                         (checker.ROOT / "scripts/site/worker.mjs").read_bytes())
        self.assertEqual(config["vars"]["MOVIE_SIZES"], {
            "/" + name: (public / name).stat().st_size for name in checker.FILM_SHA256
        })

    def test_pages_preserves_media_and_redirects_with_or_without_scripts(self):
        destination = self.site.parent / "pages"
        with patch("sys.argv", ["check-site.py", "--stage-pages", str(destination)]):
            self.assertEqual(checker.main(), 0)
        self.assertEqual({file.name for file in destination.iterdir()}, checker.ASSETS)
        for name in checker.ASSETS - {"index.html", "site.js"}:
            self.assertEqual((destination / name).read_bytes(), (self.site / name).read_bytes())
        index = (destination / "index.html").read_text()
        self.assertIn('<noscript><meta http-equiv="refresh" content="0;url=https://rebrab.app/">', index)
        self.assertIn('<script src="site.js"></script>', index)
        self.assertIn('property="og:image" content="https://rebrab.app/rebrab.jpg"', index)
        self.assertNotIn('rel="preload"', index)
        self.assertEqual((destination / "site.js").read_text().strip(),
                         'location.replace("https://rebrab.app/" + location.search + location.hash);')
