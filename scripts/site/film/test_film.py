"""Check the edit and the two published mixes without rendering any Blender scenes.

Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import csv
import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace

import film
import foley
import numpy as np
import picture
import rescore
import verify
from PIL import Image, PngImagePlugin
from scipy.io import wavfile
from timing import (
    DOWN,
    END_PLATE,
    FPS,
    FRAMES,
    LEAD,
    PLATES,
    RAILS,
    RATE,
    SAMPLES,
    SITE,
    STEP,
    STILL_PLATE,
    UP,
    frame_no,
    lockup,
    music,
)


class EditTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.job = Path(scratch.name)

    def test_resume_only_reuses_compatible_files(self):
        config = SimpleNamespace(resume=False, cpu=True, draft=True, target="sound")
        original = film.prepare(self.job, config)
        with self.assertRaisesRegex(ValueError, "--resume"):
            film.prepare(self.job, config)
        config.resume = True
        self.assertEqual(film.prepare(self.job, config), original)
        config.draft = False
        with self.assertRaisesRegex(ValueError, "changed"):
            film.prepare(self.job, config)
        config.draft = True
        manifest = self.job / "Build.json"
        cache = self.job / "Cache"
        cache.symlink_to(manifest)
        with self.assertRaisesRegex(ValueError, "symbolic links"):
            film.prepare(self.job, config)
        cache.unlink()
        original["source"].pop("timing.py")
        manifest.write_text(json.dumps(original))
        with self.assertRaisesRegex(ValueError, "changed"):
            film.prepare(self.job, config)

    def test_plate_identity(self):
        image = self.job / "test.png"
        info = PngImagePlugin.PngInfo()
        info.add_text("Frame", "478")
        info.add_text("cycles.ViewLayer.samples", "96")
        Image.new("RGBA", (32, 18)).save(image, pnginfo=info)
        film.check_image(image, (32, 18), "RGBA", 478, 96)
        for size, frame, samples in [((18, 32), 478, 96), ((32, 18), 479, 96), ((32, 18), 478, 2)]:
            with self.subTest(size=size, frame=frame, samples=samples), self.assertRaises(ValueError):
                film.check_image(image, size, "RGBA", frame, samples)

    def test_exposure_preserves_stationary_colors(self):
        counts = {picture.samples(music(i)) for i in range(FRAMES)}
        for count in counts:
            linear, encoded = picture.exposure_tables(count)
            np.testing.assert_array_equal(encoded[linear.astype("uint32") * count], np.arange(256))

    def test_badge_light_and_final_hold(self):
        self.assertEqual(PLATES["finale"][-2:], (STILL_PLATE, END_PLATE))
        (self.job / "shapes.json").write_text("{}")
        Image.new("RGB", (4, 4)).save(self.job / "ember.png")
        for tall in (False, True):
            stage = picture.Stage(self.job, tall, 384, self.job)
            folder = stage.directory / "finale"
            folder.mkdir(parents=True)
            x, y, width = lockup(music(STILL_PLATE), tall)
            px, py = round(x * stage.scale), round(y * stage.scale)
            for frame, level in [(STILL_PLATE, 30), (END_PLATE, 220)]:
                light = Image.new("RGBA", (stage.width, stage.height))
                light.paste((level, level, level, 255), (px - 9, py - 9, px + 9, py + 9))
                light.save(folder / f"{frame:04d}.png")
            levels = []
            for i in range(STILL_PLATE, END_PLATE + 1):
                self.assertEqual(lockup(music(i), tall), (x, y, width))
                frame = picture.exposure(stage, i, 1)
                levels.append(int(frame[py, px, 0]))
            steps = np.diff(levels)
            self.assertGreater(steps.min(), 0)
            self.assertLessEqual(steps.max(), 4)
            held = frame.copy()
            for i in range(END_PLATE + 1, FRAMES):
                self.assertTrue(np.array_equal(held, picture.exposure(stage, i, 1)), i)

    def test_music_with_and_without_lead(self):
        # An editor can supply a beat-aligned stem or a full-length timeline stem.
        music_only = np.zeros((48 * STEP, 2), dtype=np.float32)
        music_only[0] = [0.25, -0.5]
        full = foley.align(music_only)
        self.assertEqual(full.shape, (SAMPLES, 2))
        self.assertEqual(np.flatnonzero(full[:, 0]).tolist(), [LEAD])
        path = self.job / "cue.wav"
        for audio in (music_only, full):
            wavfile.write(path, RATE, audio)
            np.testing.assert_array_equal(foley.read(path), full)

    def test_bad_cue_never_creates_a_mix(self):
        for name in rescore.OUTPUTS:
            (self.job / name).touch()
        cue = self.job / "cue.wav"
        dest = self.job / "NewMix"
        for label, rate, data in [
            ("mono", RATE, np.zeros(100)),
            ("sample rate", 44100, np.zeros((100, 2))),
            ("length", RATE, np.ones((SAMPLES - 1, 2), np.int16)),
            ("corrupt", RATE, np.full((SAMPLES, 2), np.nan, np.float32)),
            ("silence", RATE, np.zeros((SAMPLES, 2), np.int16)),
            ("unfinished tail", RATE, np.full((48 * STEP, 2), 0.25, np.float32)),
        ]:
            with self.subTest(case=label):
                wavfile.write(cue, rate, data)
                with self.assertRaises(ValueError):
                    rescore.rescore(self.job, cue, dest)
                self.assertFalse(dest.exists())


class PublishedSoundTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        scratch = tempfile.TemporaryDirectory()
        cls.addClassCleanup(scratch.cleanup)
        cls.job = Path(scratch.name)
        film.sound(cls.job)
        cls.master = cls.job / "Sound/Mix.wav"

    def test_cue_sheet_and_contacts(self):
        self.assertLess(DOWN[0], DOWN[1])
        self.assertLess(DOWN[1], UP[1])
        self.assertLess(UP[1], UP[0])
        with (self.job / "Cues.csv").open(newline="") as stream:
            cues = list(csv.DictReader(stream))
        self.assertEqual([row["cue"] for row in cues], list(film.CUES.values()))
        for row in cues:
            beat = float(row["beat"])
            frame = int(row["frame_60fps"])
            sample = int(row["sample"])
            self.assertEqual(frame, frame_no(beat))
            self.assertEqual(sample, round(LEAD + beat * STEP))
            self.assertLessEqual(abs((frame + 0.5) * RATE / FPS - sample), RATE / FPS / 2)
        # Measure the rendered transients independently of the cue labels.
        for track, beats in [
            ("Contact", [6, 12, *DOWN, 24, 24.5, 25, 25.5, 28]),
            ("Instruments/01 Kick", DOWN),
            ("Metal", RAILS),
        ]:
            raw = foley.read(self.job / "Sound" / (track + ".wav"))
            for beat in beats:
                with self.subTest(track=track, beat=beat):
                    start = foley.onset(beat)
                    peak = np.abs(raw[start : start + RATE // FPS // 2]).max()
                    self.assertGreater(peak, 0.07)
                    self.assertGreater(peak, np.abs(raw[start - RATE // 200 : start]).max())

    def test_both_web_films_match_the_rebuilt_score(self):
        source = foley.read(self.master)
        for name, size in [("rebrab.mp4", (1920, 1080)), ("rebrab-portrait.mp4", (1080, 1920))]:
            with self.subTest(movie=name):
                report = verify.inspect(SITE / name, self.master, *size)
                self.assertEqual(report["lag_samples"], 0)
                self.assertEqual(report["samples"], SAMPLES)
                # A whole-track average can hide a damaged transient. Compare
                # the 60 ms lead and 90 ms attack around each published cue.
                audio = verify.decoded_audio(SITE / name)
                for beat, cue in film.CUES.items():
                    with self.subTest(cue=cue):
                        start = foley.onset(beat)
                        window = slice(start - RATE * 60 // 1000, start + RATE * 90 // 1000)
                        score = np.corrcoef(source[window].ravel(), audio[window].ravel())[0, 1]
                        self.assertGreater(score, 0.995)

    def test_detects_one_sample_of_drift(self):
        shifted = self.job / "shifted.wav"
        foley.write(shifted, np.roll(foley.read(self.master), 1, axis=0))
        with self.assertRaisesRegex(ValueError, "offset"):
            verify.inspect(SITE / "rebrab.mp4", shifted, 1920, 1080)


if __name__ == "__main__":
    unittest.main()
