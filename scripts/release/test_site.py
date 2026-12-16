"""Regression checks for the public download page and its on-demand film.

Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import importlib.util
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
