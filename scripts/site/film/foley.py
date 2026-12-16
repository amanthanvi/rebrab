"""Synthesize the short air, switch and metal sounds for the Rebrab film.
Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import argparse
import json
import re
import subprocess
import wave
from pathlib import Path

import numpy as np
from scipy import ndimage, signal
from scipy.io import wavfile
from timing import DOWN, FPS, FRAMES, LEAD, RAILS, RATE, SAMPLES, STEP, UP


def level(db):
    return 10 ** (db / 20)


def db(x):
    return 20 * np.log10(np.maximum(1e-10, x))


def envelope(v):
    return np.sin(np.clip(v, 0, 1) * np.pi * 0.5) ** 2


def filter_band(x, low, high):
    return signal.sosfilt(signal.butter(2, [low, high], fs=RATE, btype="band", output="sos"), x, axis=0)


def ticks(sec):
    return np.arange(round(sec * RATE)) / RATE


def onset(b):
    return round(LEAD + STEP * b)


def put(total, at, values):
    lo = max(0, at)
    hi = min(len(total), at + len(values))
    if hi > lo:
        total[lo:hi] += values[lo - at : hi - at]


def stereo(x, pan=0):
    angle = np.clip(pan + 1, 0, 2) * np.pi * 0.25
    return np.stack((x * np.cos(angle), x * np.sin(angle)), axis=1)


def measure(x):
    result = subprocess.run(
        [
            "ffmpeg",
            "-hide_banner",
            "-nostats",
            "-f",
            "f32le",
            "-ar",
            str(RATE),
            "-ac",
            "2",
            "-i",
            "pipe:0",
            "-af",
            "ebur128=peak=true:framelog=verbose",
            "-f",
            "null",
            "-",
        ],
        input=x.astype("<f4").tobytes(),
        capture_output=True,
        check=True,
    )
    end = result.stderr.decode().split("Summary:")[-1]
    return {
        out: float(re.search(r"\b" + key + r":\s*(-?[.0-9]+)", end)[1])
        for key, out in [("I", "lufs"), ("LRA", "range_lu"), ("Peak", "true_peak_db")]
    }


def normal(x):
    return x / max(1e-7, np.max(abs(x)))


def write(path, x):
    assert x.shape == (SAMPLES, 2)
    assert np.isfinite(x).all() and abs(x).max() < 0.999998
    raw = np.rint(x.ravel() * 8388608).astype("<i4").view("u1").reshape(-1, 4)
    with wave.open(str(path), "wb") as f:
        f.setparams((2, 3, RATE, SAMPLES, "NONE", "not compressed"))
        f.writeframes(raw[:, :3].tobytes())


def read_cue(path):
    """Read a prepared cue, keeping its original time origin."""
    # Even a 64-bit stereo WAV, including headers, fits comfortably in 20 MB.
    if path.stat().st_size > 20_000_000:
        raise ValueError("Trim the music to the film length before mixing")
    rate, music = wavfile.read(path)
    if rate != RATE or music.ndim != 2 or music.shape[1] != 2 or music.dtype.kind not in ("i", "f"):
        raise ValueError("Use signed PCM or floating-point stereo audio at 48 kHz")
    if len(music) not in (48 * STEP, SAMPLES):
        raise ValueError(f"Use {48 * STEP} samples from the downbeat or {SAMPLES} with a {LEAD}-sample lead")
    if not np.isfinite(music).all():
        raise ValueError("Unreadable audio samples")
    if music.dtype.kind == "i":
        music = music.astype(float) / (1 << (music.dtype.itemsize * 8 - 1))
    return music.astype(float, copy=False)


def align(music):
    if len(music) == 48 * STEP:
        return np.pad(music, ((LEAD, SAMPLES - LEAD - len(music)), (0, 0)))
    return music


def read(path):
    return align(read_cue(path))


class Sounds:
    def __init__(self):
        self.rng = np.random.default_rng(605385)
        self.tracks = {k: np.zeros((SAMPLES, 2), float) for k in ("Air", "Contact", "Metal")}

    def noise(self, t, lo, hi):
        layer = filter_band(self.rng.standard_normal(len(t)), lo, hi)
        return layer / (layer.std() + 1e-8)

    def add(self, key, b, x, peak, pan=0, early=0):
        sound = stereo(x, pan) if x.ndim == 1 else x
        put(self.tracks[key], onset(b) - round(early * RATE), normal(sound) * level(peak))

    def sail(self, b, length, peak, side=0.85, low=0):
        t = ticks(length)
        # A soft push followed by the much shorter trailing edge.
        r = t - 0.67 * length
        width = np.where(r < 0, 0.277, 0.123) * length
        shape = np.exp(-((r / width) ** 2)) * envelope(t / 0.041) * envelope((length - t) / 0.055)
        pitch = 1 - t / length
        layers = self.noise(t, 125, 901) * (1 + low)
        layers += 0.52 * self.noise(t, 675, 2965) * pitch
        layers += 0.22 * self.noise(t, 2200, 10350) * np.exp(-np.square(r / (length * 0.124)))
        layers += 0.26 * self.noise(t, 1480, 1790) * np.exp(-np.square(r / (length * 0.19)))
        layers += 0.36 * self.noise(t, 290, 425)
        layers += (0.19 + low * 0.49) * self.noise(t, 55, 132)
        pan = side * np.tanh(r * 6 / length)
        x = stereo(layers * shape, pan)
        x[:, 1] = 0.81 * x[:, 1] + 0.22 * np.roll(x[:, 1], 19)
        self.add("Air", b, x, peak, early=length * 0.67)

    def key(self, b, kind, peak, pan=0, tune=1):
        # Damped shell, desk and switch. The recoil has its own lighter contact.
        f0 = {"mouse": 866, "cap": 368, "letter": 436, "return": 265, "lift": 683, "tick": 936}[kind] * tune
        t = ticks(0.173)
        decay = {"mouse": 0.017, "cap": 0.036, "letter": 0.029, "return": 0.049, "lift": 0.013, "tick": 0.023}[
            kind
        ]
        tap = np.zeros(len(t))
        for mult, v, d in [
            (1, 1, 1),
            (1.87, 0.48, 0.64),
            (3.19, 0.35, 0.61),
            (4.52, 0.41, 0.44),
            (7.13, 0.32, 0.41),
        ]:
            phase = 2 * np.pi * f0 * mult * (t + 0.00043 * (1 - np.exp(-t / 0.002)))
            tap += v * np.sin(phase) * np.exp(-t / (d * decay * 0.421))
        tap += 0.59 * self.noise(t, 320, 4450) * np.exp(-t / (decay * 0.33))
        tap += 0.87 * self.noise(t, 2400, 12150) * np.exp(-t / 0.0021)
        if kind in ("cap", "letter", "return"):
            tap += 1.07 * np.sin(np.pi * 2 * f0 * 0.437 * t) * np.exp(-t / (decay * 0.53))
            tap += 0.5 * self.noise(t, 214, 3200) * np.exp(-np.square((t - 0.011) / 0.00287))
            tap += 0.37 * self.noise(t, 610, 8400) * np.exp(-np.square((t - 0.024) / 0.004))
            self.add(
                "Contact",
                b,
                self.noise(t[:1540], 1300, 9420) * np.sin(np.linspace(0, np.pi, 1540)) ** 2,
                peak - 15,
                pan,
                early=1540 / RATE,
            )
        tap *= envelope(t / 0.000257)
        self.add("Contact", b, tap, peak, pan)
        if kind in ("mouse", "letter", "return"):
            self.key(b + (0.171 if kind == "mouse" else 0.207), "lift", peak - 4.7, pan, tune * 1.21)

    def zing(self, b, f, peak, pan=0, tau=0.113):
        t = ticks(6.4 * tau)
        tone = np.zeros(len(t))
        for m, v, d in [
            (1, 1, 0.91),
            (2.003, 0.43, 0.59),
            (2.728, 0.15, 0.162),
            (4.187, 0.41, 0.104),
            (5.74, 0.12, 0.069),
        ]:
            arg = 2 * np.pi * (f * m * t - 0.047 * np.exp(-t / 0.008) * m)
            tone += v * np.sin(arg) * np.exp(-t / (tau * d))
        tone += 0.44 * self.noise(t, 1950, 9720) * np.exp(-t / 0.0022)
        tone *= envelope(t / 0.00136) * envelope((t[-1] - t) / 0.019)
        self.add("Metal", b, tone, peak, pan)

    def room(self):
        # Short stereo reflections. High frequencies have a shorter decay.
        for name, amplitude, length in [("Contact", 0.18, 0.23), ("Air", 0.20, 0.51), ("Metal", 0.49, 0.94)]:
            t = ticks(length)
            total = self.tracks[name]
            dry = total.mean(axis=1)
            for ch in range(2):
                kernel = (
                    self.noise(t, 300, 7900) * np.exp(-10 * t / length)
                    + self.noise(t, 190, 3100) * np.exp(-6.8 * t / length)
                ) * envelope((t - 0.011) / 0.026)
                kernel /= np.linalg.norm(kernel)
                for dt, v in [(0.004, 0.23), (0.008, 0.21), (0.021, -0.26), (0.035, 0.14)]:
                    kernel[round((dt + self.rng.uniform(-0.002, 0.002)) * RATE)] += v
                total[:, ch] += amplitude * signal.oaconvolve(dry, kernel)[:SAMPLES]
        gain = envelope(np.arange(SAMPLES) / 1260) * envelope((SAMPLES - 2208 - np.arange(SAMPLES)) / 18000)
        for x in self.tracks.values():
            x *= gain[:, None]

    def design(self):
        # The camera travels along the glyphs, crosses the display and
        # dives into the key. Leave the quiet stretches to the music.
        for args in [
            (0, 0.266, -24, 0.82, 0.6),
            (0.858, 0.324, -27, -0.6, 0),
            (1.95, 0.41, -24, -0.55, 0.27),
            (3.7, 0.642, -22, 0.63, 0.55),
            (7.31, 0.468, -27, 0.59, 0.16),
            (7.988, 0.214, -25, 0.1, 0.42),
            (8.99, 0.254, -26, 0.16, 0.4),
            (11.27, 0.624, -27, -0.43, 0.28),
            (12.12, 0.324, -26, 0.53, 0),
            (13.886, 0.296, -28, -0.59, 0.28),
            (14.563, 0.669, -22, -0.51, 0.53),
            (15.59, 0.408, -27, -0.78, 0.53),
            (16.55, 0.454, -24, 0.89, 0.51),
            (18.297, 0.65, -22, 0.48, 0.64),
            (19.78, 0.317, -28, -0.6, 0.17),
            (22.106, 0.432, -27, -0.25, 0.13),
            (28.18, 0.388, -25, 0.24, 0.41),
            (31.95, 0.751, -22, 0.3, 0.64),
            (34.489, 0.762, -23, -0.87, 0.53),
            (36.688, 0.943, -21.5, 0.61, 0.57),
            (38.054, 0.493, -24, -0.18, 0.21),
            (39.944, 0.625, -22, 0.33, 0.64),
            (41.527, 0.442, -25, -0.81, 0.31),
            (43.986, 0.435, -26, 0.16, 0.33),
        ]:
            self.sail(*args)
        for args in [
            (0, 932.33, -26, -0.54, 0.078),
            (0.995, 1244.51, -26, 0.33, 0.094),
            (2, 622.25, -24, -0.04, 0.153),
            (4, 1864.65, -29, -0.18, 0.124),
            (12.02, 932.33, -25, -0.21, 0.153),
            (12.316, 1244.51, -30, 0.49, 0.116),
            (20.004, 622.25, -26, 0.31, 0.092),
            (20.204, 932.33, -31, -0.51, 0.075),
            (28.515, 1244.51, -27, 0.41, 0.131),
            (32.043, 1864.65, -28, -0.34, 0.095),
            (35.926, 622.25, -23, -0.46, 0.11),
            (RAILS[0], 932.33, -23, -0.32, 0.124),
            (RAILS[1], 1244.51, -24, 0.10, 0.125),
            (RAILS[2], 1864.65, -26, 0.34, 0.172),
            (40.025, 466.164, -25, 0.13, 0.195),
            (42.022, 1244.51, -27, -0.24, 0.131),
            (44, 622.25, -26, 0.06, 0.348),
        ]:
            self.zing(*args)
        for b in (6, 12):
            self.key(b, "mouse", -14.9, 0.04)
        self.key(22.006, "letter", -17.6, -0.045, 0.878)
        for b, pan, scale in [(DOWN[0], -0.29, 0.885), (DOWN[1], 0.24, 1.063)]:
            self.key(b, "cap", -12.8, pan, scale)
        self.key(UP[1], "lift", -19, 0.26, 0.8)
        self.key(UP[0], "lift", -19, -0.29, 1.11)
        for i, f in enumerate([0.936, 1.078, 0.965, 1.04]):
            self.key(24 + i * 0.5, "letter", -16.85, -0.15 + i * 0.075, f)
        self.key(27.497, "tick", -20.6, 0.26, 0.762)
        self.key(28, "return", -14.1, 0.12)
        for i in range(6):
            self.key(6.354 + i * 0.202, "tick", -27 + i * 0.42, -0.64 + 0.11 * i, 0.614 + 0.11 * i)
            self.key(35.82 + i * 0.163, "tick", -25.2 + i * 0.31, 0.58 - 0.18 * i, 1.12 - 0.086 * i)
        for i in range(5):
            self.key(28.368 + 0.191 * i, "tick", -26.3, -0.47 + 0.08 * i, 0.85 + 0.067 * i)
        # Preserve the transients over the score. Only the short mechanical
        # details approach the music in level, and only on key-down.
        for name, lift in [("Air", 6.5), ("Metal", 3.75), ("Contact", 6.75)]:
            self.tracks[name] *= level(lift)
        self.room()
        return self.tracks


def master(music, tracks, dest, instruments=()):
    dest.mkdir(exist_ok=True, parents=True)
    fx = sum(tracks.values())
    raw = music + fx
    gain = 10 ** ((-14.33 - measure(raw)["lufs"]) / 20)
    # Gentle stereo-linked protection leaves the tonal body of the music alone.
    near = ndimage.maximum_filter1d(abs(raw).max(axis=1), round(0.016 * RATE) + 1)
    reduction = np.maximum(0, db(gain * near) + 2.16)
    gain = gain * level(-ndimage.uniform_filter1d(reduction, round(0.011 * RATE)))[:, None]
    combined = raw * gain
    for name, track in {"Music": music, **tracks, "Sound design": fx, "Mix": raw}.items():
        write(dest / (name + ".wav"), track * gain)
    if instruments:
        # Print the same time-varying gain to every instrument. The editor
        # can mute a part without moving the rest of the mix off the grid.
        folder = dest / "Instruments"
        folder.mkdir(exist_ok=True)
        residual = read(dest / "Music.wav")
        for path in instruments:
            write(folder / path.name, read(path) * gain)
            residual -= read(folder / path.name)
        if abs(residual).max() > 2e-6:
            raise ValueError("Instrument tracks no longer sum to the music mix")
    data = {
        "sample_rate": RATE,
        "samples": SAMPLES,
        "fps": FPS,
        "frames": FRAMES,
        "grid": {"beat_zero": LEAD, "samples_per_beat": STEP, "logo_hit": onset(44)},
        "music": measure(music * gain),
        "effects": measure(fx * gain),
        "mix": measure(combined),
        "gain_min_db": round(float(db(gain.min())), 3),
        "gain_max_db": round(float(db(gain.max())), 3),
    }
    print(json.dumps(data))
    (dest / "Levels.json").write_text(json.dumps(data, indent=2) + "\n")
    return data


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("score", type=Path)
    p.add_argument("dest", type=Path)
    p.add_argument("--stems", type=Path, help="Directory of isolated instruments for a remix")
    args = p.parse_args()
    stems = sorted(args.stems.glob("*.wav")) if args.stems else []
    if args.stems and not stems:
        p.error("No instrument stems in the supplied folder")
    master(read(args.score), Sounds().design(), args.dest, stems)
