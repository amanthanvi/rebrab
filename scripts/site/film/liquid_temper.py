#!/usr/bin/env python3
# Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""Liquid Temper, an original 48-beat score for Rebrab.

This program is free software under the GNU General Public License version 3
only, without any warranty. See https://www.gnu.org/licenses/gpl-3.0.html
for the terms. The original score and rendered audio are licensed under the
same GPL-3.0-only terms as this generator.

Render and verify with Python, NumPy, SciPy and FFmpeg. No external media.
"""
import argparse
import csv
import re
import subprocess
import wave
from itertools import pairwise
from pathlib import Path

import numpy as np
from scipy import ndimage as ndi
from scipy import signal as dsp

RATE = 48_000
STEP = 23_340  # Quarter note, in samples
DURATION = STEP / RATE
LENGTH = 48 * STEP
ROOT = Path(__file__).resolve().parent
NAME = "Liquid Temper.wav"
HEAVY = (0, 1, 4, 8, 9, 12, 16, 17, 20, 24, 25, 28, 32, 33, 36, 40, 41)
BACK = tuple(range(2, 43, 4))
PARTS = (
    "01 Kick",
    "02 Backbeat",
    "03 Metal",
    "04 Bass",
    "05 Chords",
    "06 Ribbon",
    "07 Keys",
    "08 Swells",
    "09 Signature",
)
TAU = 2 * np.pi
random = np.random.default_rng(8244310)
channels = {name[3:]: np.zeros((2, LENGTH)) for name in PARTS}
pressure = np.zeros(LENGTH)


def note(n):
    return 440 * 2 ** ((n - 69) / 12)


def curve(x):
    y = np.clip(x, 0, 1)
    return y * y * (3 - 2 * y)


def fade(t, attack, hold, release):
    return curve(t / attack) * curve((hold + release - t) / release)


def ticks(seconds):
    return np.arange(round(seconds * RATE)) / RATE


def osc(phase):
    return np.sin(TAU * phase)


def bp(x, lower, upper, order=2):
    return dsp.sosfilt(dsp.butter(order, [lower, upper], "band", fs=RATE, output="sos"), x)


def air(t, lo, hi):
    return bp(random.normal(size=t.size), lo, hi) / np.sqrt((hi - lo) * 2 / RATE)


def lr(p):
    return np.array([np.sqrt(1 - p), np.sqrt(1 + p)])[:, None]


def strike(part, q, value, level=1.0, pos=0.0, delay=0.0):
    start = round(q * STEP + delay * RATE)
    n = min(value.shape[-1], LENGTH - start)
    assert 0 <= start < LENGTH and n > 0
    channels[part][:, start : start + n] += value[..., :n] * lr(pos) * level


def db(v):
    return 20 * np.log10(np.maximum(v, 1.0e-10))


def voltage(v):
    return 10 ** (v / 20)


def piston(q, energy, ghost=False):
    """A swept membrane caught by a second, shorter, hollow striker."""
    t = ticks(0.43)
    u = t * (1.32 if ghost else 1)
    phase = 48.9 * t + 2.20 * (1 - np.exp(-35 * u)) + 0.83 * (1 - np.exp(-378 * u))
    skin = np.tanh(1.55 * osc(phase) + 0.17 * osc(2 * phase - 0.14))
    skin *= np.exp(-6.0 * u) * curve((0.325 - u) / 0.182)
    edge = 0.34 * osc(269 * t + 0.18 * (1 - np.exp(-102 * t))) * np.exp(-58 * t)
    edge += 0.27 * air(t, 1000, 5600) * np.exp(-302 * t)
    strike("Kick", q, (skin + edge) * curve(t / 0.00024), 0.559 * energy)
    # Write the actual head envelope to the ducking key.
    start = round(q * STEP)
    key = curve(t / 0.0018) * np.exp(-np.maximum(0, u - 0.028) / 0.074) * curve((0.40 - u) / 0.10)
    pressure[start : start + len(t)] = np.maximum(pressure[start : start + len(t)], key * energy)


def anvil(q, a=1, thin=1):
    """Resonant rim, skin, staggered short noise bursts and spring decay."""
    t = ticks(0.53)
    u = t * thin
    phi = 168 * t + 0.56 * (1 - np.exp(-121 * u))
    metal = sum(
        g * osc(phi * h) * np.exp(-u / d)
        for h, g, d in [(1, 0.68, 0.066), (1.88, 0.31, 0.035), (3.11, 0.18, 0.018), (5.44, 0.11, 0.012)]
    )
    bursts = np.zeros_like(t)
    for hit, amp, d in [(0, 1, 0.009), (0.009, 0.76, 0.004), (0.015, 0.86, 0.006), (0.024, 0.64, 0.043)]:
        bursts += amp * np.exp(-np.maximum(u - hit, 0) / d) * curve((u - hit) / 0.0003)
    snap = 0.29 * air(t, 850, 5600) * bursts + 0.125 * air(t, 5030, 14200) * np.exp(-u / 0.049)
    rustle = 0.074 * air(t, 1700, 3400) * np.exp(-u / 0.106) * curve((0.34 - u) / 0.119)
    strike("Backbeat", q, np.tanh(metal + snap + rustle) * fade(u, 0.00039, 0.34, 0.14), 0.78 * a)
    for side in (-1, 1):
        x = air(t, 900, 7600) * fade(u, 0.001, 0.18, 0.04) * np.exp(-u / 0.058)
        strike("Backbeat", q, x, 0.061 * a, side * 0.78, 0.015 + side * 0.003)


def dust(q, a, p, length=0.023, offset=0.0, brush=False):
    # A cluster of free, inharmonic high modes mixed with band-limited air.
    t = ticks(length * 7)
    modes = sum(osc(t * h + random.random()) for h in (4941, 6723, 7864, 9407, 12441)) * 0.205
    hiss = air(t, 6930 if not brush else 4580, 16100)
    x = (0.49 * modes + 0.93 * hiss) * np.exp(-t / length)
    x *= fade(t, 0.005 if brush else 0.00021, 4.5 * length, 2.5 * length)
    strike("Metal", q, x, 0.107 * a, p, offset)


def pipe(q, a, p, rate=1.0, offset=0.0):
    t = ticks(0.184)
    u = rate * t
    x = sum(
        gain * osc(u * f) * np.exp(-u / d)
        for f, gain, d in [(655, 0.57, 0.021), (1159, 0.69, 0.032), (1700, 0.25, 0.017), (2937, 0.25, 0.008)]
    )
    x += 0.44 * air(t, 1850, 8100) * np.exp(-u / 0.008)
    strike("Metal", q, x * fade(t, 0.00024, 0.101, 0.083), 0.161 * a, p, offset)


def motor(q, n, d, a, end=None):
    """Separate sub and drive oscillators with a moving harmonic emphasis."""
    dur = d * DURATION
    t = ticks(dur + 0.069)
    freq = note(n)
    bend = 0
    if end is not None:
        ramp = min(0.081, dur * 0.54)
        r = np.maximum(0, t - (dur - ramp))
        bend = (note(end) - freq) * np.where(r < ramp, 0.5 * r * r / ramp, r - 0.5 * ramp)
    phase = t * freq + bend + 0.14 * (1 - np.exp(-56 * t))
    sub = osc(phase) + 0.21 * osc(phase * 2 + 0.013)
    growl = np.zeros_like(t)
    # Upper harmonics open at each attack, then track the low oscillator.
    for h, v in [
        (2, 0.36),
        (3, 0.35),
        (4, 0.22),
        (5, 0.17),
        (6, 0.11),
        (7, 0.12),
        (9, 0.082),
        (10, 0.061),
        (12, 0.06),
        (15, 0.044),
        (17, 0.036),
        (21, 0.022),
    ]:
        wiggle = 0.014 * osc(2.87 * t + h * 0.07) * curve(t / 0.055)
        growl += v * osc(h * phase + wiggle) * np.exp(-(h / 3.8) * t / 0.36)
    bend_gain = 1 + 0.15 * curve((t - dur + 0.084) / 0.065) if end is not None else 1
    growl = np.tanh(1.68 * growl) * (0.8 + 0.2 * osc(t * 3 + 0.2)) * bend_gain
    x = np.tanh(1.15 * sub + 0.78 * growl)
    x *= (0.83 + 0.17 * np.exp(-t / 0.09)) * fade(t, 0.0048, dur, 0.069)
    strike("Bass", q, x, 0.331 * a)


def ribbon(q, n, d, a=1, from_note=None, pan=0.0):
    """Portamento, breath and a soft brass edge. Sustain has delayed vibrato."""
    duration = d * DURATION
    t = ticks(duration + 0.103)
    origin = n - 0.33 if from_note is None else from_note
    slide = min(0.076, duration * 0.42) if from_note is not None else 0.023
    motion = 0.102 * osc(5.32 * t + 0.15) * curve((t - 0.071) / 0.173)
    pitch = n + (origin - n) * (1 - curve(t / slide)) + motion
    phase = np.cumsum(note(pitch)) / RATE
    env = fade(t, 0.0085, duration, 0.103) * (0.83 + 0.17 * np.exp(-10 * t))
    port = np.exp(-t / 0.13)
    # Detuned left/right reeds wrap a dry central core. High modes retreat while
    # the note sustains. Each new attack carries a softened breath transient.
    for side in (0, -1, 1):
        p = phase * (1 + side * 0.0049) + (0.025 * osc(t * 0.73 + side * 0.075) if side else 0)
        tone = np.zeros_like(t)
        for h, g in [
            (1, 1),
            (2, 0.52),
            (3, 0.37),
            (4, 0.255),
            (5, 0.141),
            (6, 0.096),
            (7, 0.091),
            (8, 0.068),
            (9, 0.045),
            (10, 0.041),
            (12, 0.037),
            (13, 0.023),
        ]:
            weight = 1.0 if h <= 2 else 0.48 + 0.52 * port ** (h * 0.26)
            tone += g * weight * osc(h * p + 0.056 * h + 0.017 * h * osc(1.09 * t))
        tone += (0.34 if side else 0.25) * osc(0.5 * p - 0.13)
        tone = np.tanh(0.82 * tone) + 0.056 * tone
        gain = 0.149 if side == 0 else 0.067
        position = pan if side == 0 else side * 0.87
        strike("Ribbon", q, tone * env, gain * a, position, 0.0065 * abs(side) + 0.003 * max(side, 0))
    breath = air(t, 970, 7610) * env * (0.21 + 0.79 * np.exp(-50 * t))
    strike("Ribbon", q, breath, 0.058 * a, pan)


def velvet(q, notes, d, a, attack=0.075):
    """Slowly moving inner voices, with no sampled orchestra or presets."""
    t = ticks(d * DURATION + 0.33)
    env = fade(t, attack, d * DURATION, 0.33)
    for j, n in enumerate(notes):
        for side in (-1, 1):
            p = note(n) * t * 2 ** (side * (3.5 + j * 0.7) / 1200)
            p += random.random() + 0.072 * osc((0.46 + 0.045 * j) * t + side * 0.04)
            tone = osc(p) + 0.49 * osc(2 * p + 0.072) + 0.30 * osc(3 * p - 0.095)
            sheen = (0.30 + 0.15 * osc(t * 0.65 + j * 0.21)) * osc(4 * p + 0.08) + 0.078 * osc(7 * p)
            tone += sheen * (0.67 - 0.33 * osc(1.027 * t + 0.054 * j))
            strike("Chords", q, tone * env, 0.034 * a * (0.91**j), side * 0.81)


def strings(q, n, d, a, pos):
    """An airy brushed upper register on the hook, fading in after its attack."""
    t = ticks(d * DURATION + 0.24)
    carrier = note(n) * t + 0.091 * osc(3.31 * t + pos * 0.12)
    partials = osc(carrier * 2) + 0.56 * osc(carrier * 3) + 0.38 * osc(carrier * 4.01)
    sheen = osc(carrier * 6.003) * 0.22 + osc(carrier * 9.015) * 0.14
    noise = air(t, 1240, 6100) * (0.27 + 0.24 * osc(2.5 * t))
    bow = (partials + sheen + noise) * fade(t, 0.078, d * DURATION, 0.24)
    strike("Chords", q, bow, 0.031 * a, pos)


def keys(q, notes, d, a, p=0.0):
    """Short paired wire and pickup accents in the holes of the main phrase."""
    t = ticks(d * DURATION + 0.159)
    env = fade(t, 0.0026, d * DURATION, 0.159) * np.exp(-4.2 * t)
    for i, n in enumerate(notes):
        v = note(n) * t + 0.021 * (1 - np.exp(-75 * t))
        body = osc(v + 0.183 * np.exp(-t / 0.061) * osc(v * 2 + 0.059)) + 0.39 * osc(2.006 * v)
        attack = 0.41 * osc(3 * v + 0.03) + 0.24 * osc(v * 4.07) + 0.19 * osc(6 * v) + 0.16 * air(t, 1400, 5600)
        x = body + attack * np.exp(-t / 0.015)
        strike("Keys", q, x * env, a * 0.079 * (0.91**i), p, 0.005 * i)


def drums():
    # These two lists follow the picture's exact sample grid. The secondary
    # pattern deliberately leaves the heavy accents room to breathe.
    for q in HEAVY:
        piston(
            q,
            {
                0: 1.06,
                1: 0.97,
                4: 1,
                8: 1.13,
                16: 0.98,
                17: 0.91,
                20: 0.92,
                24: 1.13,
                32: 1.06,
                40: 1.11,
                41: 1.07,
            }.get(q, 1),
        )
    for q in BACK:
        anvil(q, {2: 0.89, 14: 0.92, 18: 0.73, 22: 0.91, 26: 1.03, 34: 1.02, 38: 1.02, 42: 1.13}.get(q, 0.99))
    for q, a in [
        (3.5, 0.61),
        (5.75, 0.65),
        (7.25, 0.49),
        (10.75, 0.74),
        (11.5, 0.53),
        (13.25, 0.72),
        (14.75, 0.52),
        (15.5, 0.65),
        (19.5, 0.44),
        (21.5, 0.56),
        (26.75, 0.7),
        (27.5, 0.56),
        (29.5, 0.70),
        (30.75, 0.57),
        (31.5, 0.52),
        (33.75, 0.68),
        (35.25, 0.65),
        (35.75, 0.59),
        (37.5, 0.71),
        (38.75, 0.63),
        (39.5, 0.59),
        (41.75, 0.53),
    ]:
        piston(q, a, True)
    for q, a in [
        (3.25, 0.21),
        (7.5, 0.31),
        (11.75, 0.22),
        (14.75, 0.29),
        (15.25, 0.37),
        (21.75, 0.29),
        (22.75, 0.31),
        (23, 0.38),
        (27.75, 0.33),
        (29.75, 0.27),
        (31, 0.36),
        (33.75, 0.21),
        (34.75, 0.27),
        (37.25, 0.24),
        (38.5, 0.34),
        (39, 0.39),
        (39.25, 0.26),
        (39.5, 0.53),
        (41.5, 0.29),
        (42.5, 0.38),
    ]:
        anvil(q, a, 1.8)

    # Delayed off-sixteenths put a slight swing behind the unshifted quarter.
    hat_patterns = [
        "X...x..x..o.x.X.",
        "x..xo.x.x.X.xo..",
        "x.x.X.x.o.x.X..x",
        "x.xoX..xx.xoX.x.",
        "....o...x..x..o.",
        "x..xo.x.X.x.x...",
        "X.x.X..ox.X.X.xx",
        "x.X.xoX.x.XoX.x.",
        "x.Xox.x.XoX.x.Xo",
        "X.xxX.xox.XoX..x",
        "X.x.X..xX.X.....",
    ]
    for bar, pattern in enumerate(hat_patterns):
        assert len(pattern) == 16
        for k, symbol in enumerate(pattern):
            if symbol == ".":
                continue
            q = 4 * bar + k / 4
            amp = {"X": 0.90, "x": 0.53, "o": 0.74}[symbol]
            amt = amp * random.uniform(0.85, 1.11)
            lag = 0.012 if k % 2 else 0.0018
            length = {"x": 0.015, "X": 0.023, "o": 0.067}[symbol]
            dust(q, amt, 0.30 if k % 4 else -0.28, length, lag, symbol == "o")
        if bar in [2, 3, 6, 7, 8, 9]:
            for slot in (1, 3, 5, 9, 11, 15):
                if (bar + slot) % 3 == 0:
                    continue
                dust(4 * bar + slot / 4, random.uniform(0.24, 0.39), -0.57, 0.029, 0.017, True)
    for q in (0, 8, 24, 32, 40):
        dust(q, 0.59, -0.39, 0.187, 0.002, True)
    for q, pitch in [
        (0.75, 0.93),
        (2.75, 1.29),
        (3.75, 1.0),
        (4.5, 1.03),
        (5.5, 0.84),
        (6.25, 0.91),
        (7, 1.28),
        (9.75, 0.92),
        (10.5, 0.84),
        (11.25, 1.21),
        (12.75, 0.97),
        (13.75, 0.84),
        (15, 1.41),
        (16.75, 0.96),
        (18.5, 0.86),
        (19.25, 1.24),
        (20.75, 1.04),
        (21.25, 0.86),
        (22.25, 0.91),
        (22.5, 1.19),
        (24.75, 0.96),
        (26.25, 1.1),
        (27.25, 0.82),
        (28.75, 0.98),
        (29.25, 1.16),
        (30.5, 0.9),
        (31.25, 1.26),
        (32.75, 0.97),
        (33.5, 1.25),
        (34.5, 0.81),
        (35.5, 1.20),
        (36.75, 0.92),
        (37.25, 1.12),
        (38.25, 0.84),
        (39.25, 1.03),
        (40.75, 1.13),
        (41.25, 0.9),
        (42.75, 1.12),
    ]:
        pipe(q, random.uniform(0.53, 0.86), 0.39 if pitch < 1 else -0.43, pitch, 0.009)


def bottom():
    # (beat, MIDI, gate length in beats, weight, optional glide destination).
    # The anchoring pitches trace Eb / B / Eb / Db / B / Ab / Eb / Gb / B / Ab / Bb.
    line = [
        (0, 27, 0.62, 1.04),
        (1, 27, 0.82, 1.01),
        (2.75, 34, 0.37, 0.65),
        (3.5, 25, 0.35, 0.75, 35),
        (4, 35, 1.02, 1),
        (5.25, 35, 0.30, 0.71),
        (5.75, 30, 0.44, 0.87),
        (6.75, 35, 0.57, 0.78, 25),
        (7.5, 25, 0.19, 0.65),
        (8, 27, 0.72, 1.09),
        (9, 27, 0.60, 1.03),
        (9.75, 39, 0.21, 0.63),
        (10.75, 34, 0.46, 0.81),
        (11.5, 27, 0.33, 0.76, 25),
        (12, 25, 1.00, 1.12),
        (13.25, 32, 0.34, 0.83),
        (13.75, 37, 0.24, 0.64),
        (14.75, 25, 0.40, 0.76),
        (15.5, 30, 0.29, 0.77),
        (16, 35, 0.70, 0.96),
        (17, 35, 1.14, 0.91),
        (18.75, 30, 0.34, 0.59),
        (19.5, 35, 0.33, 0.64),
        (20, 32, 1.26, 1.04),
        (21.5, 32, 0.31, 0.70),
        (22.5, 34, 0.63, 0.75, 46),
        (24, 27, 0.66, 1.09),
        (25, 27, 0.84, 1.02),
        (26.5, 39, 0.21, 0.64),
        (26.75, 34, 0.44, 0.84),
        (27.5, 27, 0.29, 0.72, 30),
        (28, 30, 0.94, 1.02),
        (29.5, 30, 0.39, 0.86),
        (30.25, 37, 0.21, 0.61),
        (30.75, 30, 0.42, 0.78),
        (31.5, 34, 0.28, 0.74, 35),
        (32, 35, 0.71, 1.06),
        (33, 35, 0.56, 1.02),
        (33.75, 42, 0.22, 0.68),
        (34.75, 35, 0.38, 0.8),
        (35.25, 30, 0.31, 0.75),
        (35.75, 35, 0.098, 0.65),
        (36, 32, 0.95, 1.02),
        (37.25, 39, 0.18, 0.55),
        (37.5, 32, 0.46, 0.85),
        (38.75, 32, 0.36, 0.77),
        (39.5, 30, 0.32, 0.79, 34),
        (40, 34, 0.76, 1.07),
        (41, 34, 0.73, 1.06),
        (42.25, 34, 0.60, 0.69, 22),
    ]
    assert tuple(int(x[0]) for x in line if x[3] > 0.90) == HEAVY
    for q, n, d, a, *bend in line:
        motor(q, n, d, a, *bend)


def harmony():
    # Colour tones move by steps through the three phrases. The last suspended
    # fourth falls to D natural before the final major third blooms.
    shapes = [
        (0, [51, 54, 58, 61, 65], 3.39, 0.71, 0.115),
        (4, [47, 54, 58, 63, 66], 3.32, 0.86, 0.082),
        (8, [51, 58, 61, 65, 66], 3.56, 0.99, 0.066),
        (12, [49, 53, 56, 58, 63], 3.37, 0.96, 0.11),
        (16, [47, 54, 58, 63, 65], 3.57, 1.21, 0.30),
        (20, [51, 54, 59, 63, 70], 2.96, 1.11, 0.17),
        (24, [51, 54, 58, 61, 65], 3.47, 0.99, 0.083),
        (28, [54, 58, 61, 65, 68], 3.34, 1.02, 0.081),
        (32, [47, 54, 58, 63, 66], 3.52, 1.03, 0.080),
        (36, [51, 54, 59, 63, 70], 3.50, 1.05, 0.088),
        (40, [53, 56, 58, 63, 65], 0.78, 1.12, 0.035),
        (41, [50, 53, 56, 58, 62], 1.64, 1.02, 0.031),
    ]
    for q, notes, d, a, attack in shapes:
        velvet(q, notes, d, a, attack)

    for q, n, d, a, position in [
        (3.5, 66, 1.11, 0.65, -0.67),
        (5.25, 63, 1.17, 0.73, 0.52),
        (8, 70, 0.61, 0.79, -0.68),
        (9, 75, 0.91, 0.93, 0.52),
        (11.5, 66, 0.74, 0.75, -0.48),
        (13.25, 68, 0.81, 0.83, 0.72),
        (14.75, 73, 0.64, 0.64, -0.62),
        (16, 70, 1.65, 0.70, 0.45),
        (18, 66, 1.25, 0.76, -0.57),
        (20, 63, 1.60, 0.72, 0.59),
        (24, 70, 0.61, 0.84, 0.64),
        (25, 75, 1, 0.98, -0.61),
        (28, 78, 0.81, 0.86, 0.50),
        (29.25, 73, 0.63, 0.76, -0.70),
        (31.41, 66, 0.84, 0.77, 0.58),
        (33, 75, 0.93, 0.78, -0.66),
        (34.5, 75, 0.51, 0.87, 0.67),
        (36, 68, 0.75, 0.76, -0.57),
        (37, 75, 1, 0.95, 0.60),
        (40, 75, 0.71, 1.02, -0.62),
        (41, 74, 0.76, 1.06, 0.52),
    ]:
        strings(q, n, d, a, position)

    patterns = [
        [(0, 0.24, 2), (0.75, 0.13, 1), (2.5, 0.36, 1), (3.25, 0.20, 2)],
        [(0.5, 0.31, 1), (1.25, 0.25, 2), (2.75, 0.30, 0), (3.5, 0.19, 1)],
        [(0.5, 0.19, 0), (1.75, 0.19, 2), (2.5, 0.44, 1), (3.25, 0.21, 2), (3.75, 0.14, 0)],
        [(0, 0.36, 1), (0.75, 0.18, 0), (1.5, 0.25, 2), (2.25, 0.29, 0), (3.5, 0.21, 2)],
        [(0, 0.46, 1), (1.75, 0.28, 0), (2.75, 0.62, 2)],
        [(0.25, 0.55, 0), (1.5, 0.25, 2), (2.5, 0.31, 1)],
        [(0.25, 0.21, 0), (0.75, 0.14, 2), (1.75, 0.25, 1), (2.5, 0.39, 2), (3.75, 0.16, 0)],
        [(0, 0.41, 1), (0.75, 0.16, 0), (1.25, 0.34, 2), (2.25, 0.20, 0), (2.75, 0.36, 1)],
        [(0, 0.22, 1), (0.5, 0.19, 0), (1.25, 0.27, 2), (2.5, 0.22, 0), (3.25, 0.21, 2), (3.75, 0.18, 1)],
        [(0.25, 0.26, 0), (0.75, 0.21, 1), (1.5, 0.25, 2), (2.25, 0.20, 0), (2.75, 0.21, 2), (3.5, 0.34, 1)],
        [(0, 0.33, 1), (0.75, 0.20, 0), (1, 0.41, 2), (2.25, 0.39, 1)],
    ]
    for bar, rhythm in enumerate(patterns):
        for j, (slot, gate, k) in enumerate(rhythm):
            tones = shapes[bar + (bar == 10 and slot >= 1)][1]
            keys(4 * bar + slot, tones[k : k + 3], gate, 0.91 if slot % 1 else 1.06, -0.30 if j % 2 else 0.36)


def lead():
    # The rising fifth, flattened seventh and tonic get different answers
    # each time. Longer notes bend up from below, short notes scoop down.
    phrases = [
        [
            (0, 70, 0.48, 0.91, 68),
            (0.75, 73, 0.17, 0.80),
            (1, 75, 0.78, 1, 73),
            (2.5, 73, 0.18, 0.74),
            (2.75, 70, 0.44, 0.91, 73),
            (3.5, 66, 0.27, 0.77),
        ],
        [
            (4, 68, 0.52, 0.79, 66),
            (4.75, 70, 0.86, 0.95, 68),
            (6.25, 66, 0.28, 0.73),
            (6.75, 63, 0.54, 0.84, 66),
        ],
        [
            (8, 70, 0.44, 0.97, 68),
            (8.75, 73, 0.16, 0.87),
            (9, 75, 0.76, 1.04, 73),
            (10.25, 77, 0.20, 0.81),
            (10.5, 75, 0.47, 0.94, 77),
            (11.25, 70, 0.31, 0.77),
        ],
        [
            (12, 68, 0.66, 0.89, 70),
            (13, 65, 0.19, 0.75),
            (13.25, 68, 0.4, 0.82, 65),
            (14.5, 70, 0.20, 0.72),
            (14.75, 73, 0.58, 0.94, 70),
        ],
        [(16, 66, 0.69, 0.87, 63), (17, 70, 1.28, 0.88, 66), (18.75, 68, 0.49, 0.72, 70)],
        [(20, 63, 0.80, 0.79, 61), (21.25, 66, 0.35, 0.76, 63), (21.75, 70, 0.98, 0.88, 66)],
        [
            (24, 70, 0.47, 1, 68),
            (24.75, 73, 0.17, 0.87),
            (25, 75, 0.72, 1.06, 73),
            (26.25, 77, 0.19, 0.81),
            (26.5, 75, 0.37, 0.99, 77),
            (27, 73, 0.18, 0.81),
            (27.5, 70, 0.29, 0.79),
        ],
        [
            (28, 78, 0.61, 0.91, 75),
            (29, 77, 0.19, 0.73),
            (29.25, 73, 0.56, 0.87, 77),
            (30.5, 70, 0.25, 0.80),
            (30.875, 68, 0.28, 0.72, 70),
            (31.5, 66, 0.16, 0.76),
        ],
        [
            (32, 70, 0.51, 0.95, 66),
            (32.75, 73, 0.18, 0.87),
            (33, 75, 0.60, 1.03, 73),
            (33.75, 78, 0.22, 0.83),
            (34.5, 75, 0.32, 0.97, 78),
            (35.25, 70, 0.28, 0.80),
        ],
        [
            (36, 68, 0.65, 0.92, 66),
            (36.75, 70, 0.22, 0.82),
            (37, 75, 0.72, 1.01, 70),
            (38.25, 73, 0.35, 0.84, 75),
            (38.75, 70, 0.35, 0.82),
            (39.5, 68, 0.21, 0.77),
        ],
        [(40, 75, 0.62, 1.0, 70), (41, 74, 0.64, 1.01, 75), (42, 70, 0.74, 0.92, 74)],
    ]
    for bar, sequence in enumerate(phrases):
        for i, event in enumerate(sequence):
            ribbon(*event, pan=-0.082 if i % 2 else 0.052)
            if bar in (2, 6, 8, 9, 10) and i in (0, 2):
                q, n, d, a = event[:4]
                ribbon(q, n - 12, d * 0.85, a * 0.35, pan=0.39)


def sweep(q, d, a, rising=True):
    t = ticks(d * DURATION)
    x = t / (d * DURATION)
    for side in (-1, 1):
        tone = 0.18 * osc(t * 241 * 2 ** (1.5 * x) + 0.4 * side)
        noise = air(t, 620, 1920) * (1 - x) + 0.54 * air(t, 2700, 12900) * x
        rush = (tone + noise) * x**2.9 * fade(t, 0.01, d * DURATION - 0.025, 0.025)
        strike("Swells", q, rush if rising else rush[::-1], 0.084 * a, side * 0.87)


def undertow(q, a, root):
    t = ticks(0.84)
    low = osc(t * note(root) + 1.73 * (1 - np.exp(-t / 0.071)))
    strike("Swells", q, low * fade(t, 0.006, 0.47, 0.37) * np.exp(-t / 0.328), a * 0.152)
    sweep(q, 1.46, 0.60 * a, False)


def finish():
    for q, span, level in [
        (4, 1.22, 0.33),
        (8, 1.72, 0.74),
        (12, 0.66, 0.36),
        (16, 1.15, 0.55),
        (20, 0.87, 0.41),
        (24, 2.33, 0.89),
        (28, 0.82, 0.46),
        (32, 1.33, 0.59),
        (36, 0.90, 0.52),
        (40, 1.75, 0.86),
        (43, 1.12, 0.55),
        (44, 0.49, 0.38),
    ]:
        sweep(q - span, span, level)
    for q, a, n in [
        (0, 0.47, 27),
        (8, 0.74, 27),
        (16, 0.39, 35),
        (24, 0.79, 27),
        (32, 0.54, 35),
        (40, 0.67, 34),
    ]:
        undertow(q, a, n)
    # A flexing sheet of metal catches a short band of light on the four
    # main phrase entrances. Its partials spread from the lead's first note.
    for q, n, a in [(0, 70, 0.68), (8, 70, 0.78), (24, 70, 0.91), (40, 75, 0.73)]:
        t = ticks(0.82)
        for side in (-1, 1):
            sheet = np.zeros_like(t)
            for j, ratio in enumerate([2.017, 2.993, 4.08, 5.36, 6.77, 8.23, 10.28, 13.82]):
                phi = t * note(n) * ratio * (1 + 0.0047 * side)
                flex = 0.48 * osc((0.87 + j * 0.11) * t + side * 0.077)
                ring = osc(phi + flex) * np.exp(-t / (0.182 - j * 0.016))
                sheet += ring * (1 - 0.058 * j)
            sheet *= fade(t, 0.0015, 0.51, 0.31) * (0.80 + 0.20 * osc(t * 4.71))
            strike("Swells", q, sheet, 0.040 * a, side * 0.86)
    # A breath before the final mark, made from the pitched air in the chord.
    t = ticks(DURATION * 1.05)
    swell = curve(t / (DURATION * 1.05)) ** 3 * curve((DURATION * 1.05 - t) / 0.025)
    for n, side in [(58, -0.63), (65, 0.65), (70, 0.18)]:
        wavelet = osc(note(n) * t * 1.002 + 0.16 * osc(1.9 * t))
        strike("Swells", 42.95, wavelet * swell, 0.033, side)

    # The logo is one compound attack. A resonant metal core gives way to a
    # warm Eb(add9). The major third and ninth open as the upper modes decay.
    t = ticks(4 * DURATION)
    anchor = osc(t * note(27) + 0.25 * (1 - np.exp(-t / 0.027))) + 0.26 * osc(t * note(39))
    strike("Signature", 44, anchor * np.exp(-t / 0.372) * curve(t / 0.005), 0.32)
    stamp = (0.44 * air(t, 1000, 6350) + osc(292 * t) + 0.38 * osc(810 * t)) * np.exp(-t / 0.016)
    strike("Signature", 44, stamp * curve(t / 0.00028), 0.15)
    for n, a, p, attack, decay in [
        (39, 0.12, 0, 0.010, 0.38),
        (46, 0.11, -0.27, 0.023, 0.41),
        (51, 0.13, 0.21, 0.006, 0.49),
        (55, 0.082, -0.31, 0.082, 0.49),
        (58, 0.118, 0.23, 0.012, 0.52),
        (63, 0.096, -0.10, 0.004, 0.43),
        (65, 0.055, 0.48, 0.088, 0.45),
        (67, 0.067, -0.52, 0.05, 0.53),
        (70, 0.061, 0.48, 0.005, 0.32),
        (75, 0.086, -0.23, 0.007, 0.38),
    ]:
        phase = note(n) * t + 0.065 * osc(0.72 * t + p * 0.14)
        ring = osc(phase) + 0.32 * osc(2.001 * phase) * np.exp(-t / 0.138)
        ring += 0.20 * osc(3.012 * phase + 0.1) * np.exp(-t / 0.068)
        ring += 0.15 * osc(5.362 * phase) * np.exp(-t / 0.032)
        strike("Signature", 44, ring * curve(t / attack) * np.exp(-t / decay), a, p)
        halo = osc(phase * 1.004 - 0.03) * np.exp(-t / (decay * 1.35)) * curve(t / 0.065)
        strike("Signature", 44, halo, a * 0.50, -p * 1.7)
    for p in [-0.8, 0.8]:
        shimmer = air(t, 2800, 14900) * curve(t / 0.018) * np.exp(-t / 0.19)
        strike("Signature", 44, shimmer, 0.018, p)


def hall(x, seconds, pre, gain):
    """Early asymmetric reflections into a damped, decorrelated stereo field."""
    t = ticks(seconds)
    source = bp(x.mean(axis=0), 240, 8700)
    start = round(RATE * pre)
    for c in range(2):
        early = air(t, 310, 8900) * np.exp(-9.5 * t / seconds)
        late = air(t, 190, 3100) * np.exp(-6.91 * t / seconds)
        ir = (0.61 * early + 0.73 * late) * curve(t / 0.021)
        ir /= np.linalg.norm(ir)
        for dt, a in [(0.003, 0.30), (0.009, -0.22), (0.021, 0.20), (0.037, 0.19), (0.055, -0.17)]:
            ir[round((dt + random.uniform(-0.002, 0.002)) * RATE)] += a
        response = dsp.oaconvolve(source, ir)
        x[c, start:] += gain * response[: LENGTH - start]


def throw(x, q, amount, side):
    delay = round(q * STEP)
    x[:, delay:] += bp(x[::-1, :-delay], 460, 4100) * lr(side) * amount


def mix():
    # Independent send returns keep the exported stems continuously aligned.
    for label, lo, hi, duck, room, pre, wet in [
        ("Kick", 27, 13100, 0, 0, 0, 0),
        ("Backbeat", 117, 16100, 0, 0.64, 0.014, 0.235),
        ("Metal", 495, 16900, 0, 0.52, 0.006, 0.20),
        ("Bass", 24, 3200, 0.69, 0, 0, 0),
        ("Chords", 142, 8800, 0.39, 1.68, 0.022, 0.315),
        ("Ribbon", 162, 11700, 0.13, 1.42, 0.034, 0.31),
        ("Keys", 231, 10600, 0.11, 0.77, 0.013, 0.21),
        ("Swells", 27, 15500, 0.39, 1.26, 0.012, 0.25),
        ("Signature", 24, 15300, 0, 1.62, 0.018, 0.32),
    ]:
        x = bp(channels[label], lo, hi)
        if label == "Ribbon":
            throw(x, 0.75, 0.182, -0.73)
            throw(x, 1.5, 0.071, 0.59)
        if label == "Keys":
            throw(x, 0.5, 0.164, 0.69)
        if room:
            hall(x, room, pre, wet)
        # Widen upper partials only. Keep sub-bass coherent on one speaker.
        if label in ("Chords", "Ribbon", "Keys", "Metal", "Signature"):
            x += 0.25 * bp(x - x.mean(axis=0), 350, 13500)
        if label in ("Ribbon", "Keys", "Signature"):
            x += 0.29 * bp(x, 1150, 8600, 1)
        x *= 1 - duck * pressure
        channels[label] = x

    beats = np.arange(LENGTH) / STEP
    # Phrase automation and reserved silence. Stereo fades are linked.
    gain = 1 - 0.16 * curve((beats - 15.1) / 0.95) * curve((24 - beats) / 0.95)
    gain *= 1 + 0.073 * curve((beats - 23.7) / 0.4) * curve((42.9 - beats) / 1.1)
    for q, width, atten in [
        (8, 0.28, 0.49),
        (16, 0.21, 0.42),
        (24, 0.64, 0.82),
        (32, 0.25, 0.57),
        (40, 0.25, 0.53),
        (44, 0.85, 0.99),
    ]:
        gain *= 1 - atten * curve((beats - q + width + 0.25) / 0.25) * curve((q - beats) / 0.083)
    for name, x in channels.items():
        if name not in ("Swells", "Signature"):
            x *= gain * curve((44 - beats) / 0.11)
        # A tapered end after the decay, with 15 ms of exact digital silence.
        x *= curve((48 - beats - 0.032) / 1.23)


def meter(x):
    result = subprocess.run(
        [
            "ffmpeg",
            "-nostats",
            "-hide_banner",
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
        input=x.T.astype("<f4").tobytes(),
        capture_output=True,
        check=True,
    )
    summary = result.stderr.decode().split("Summary:")[-1]
    return tuple(float(re.search(r"\b" + key + r":\s*(-?[.0-9]+)", summary)[1]) for key in ["I", "LRA", "Peak"])


def master():
    raw = sum(channels.values())
    avg = ndi.uniform_filter1d((raw**2).mean(axis=0), round(0.098 * RATE))
    reduction = np.maximum(0, db(np.sqrt(np.maximum(avg, 0))) + 16) * 0.27
    envelope = voltage(-ndi.uniform_filter1d(reduction, round(0.06 * RATE)))
    staged = raw * envelope
    target = -14.3
    lift = target - meter(staged)[0]
    # Sample-linked lookahead with no waveform hard clipping. Check true peak
    # independently through the FFmpeg oversampling meter after each pass.
    look = ndi.maximum_filter1d(abs(staged).max(axis=0), round(0.014 * RATE) + 1)
    ceiling = -1.85
    for _ in range(6):
        weight = np.minimum(0, ceiling - lift - db(look))
        gain = envelope * voltage(lift + ndi.uniform_filter1d(weight, round(0.010 * RATE)))
        measured, span, peak = meter(raw * gain)
        if peak > -1.45:
            ceiling -= peak + 1.55
        elif abs(target - measured) < 0.11:
            break
        lift += target - measured
    print(
        f"Peak gain reduction {-weight.min():.2f} dB, integrated {measured:.1f} LUFS, "
        f"LU range {span:.1f}, {peak:.1f} dBTP"
    )
    for label, track in channels.items():
        track *= gain
        print(
            f"{label:11s} RMS {db(np.sqrt(np.mean(track**2))):5.1f} dBFS, "
            f"peak {db(abs(track).max()):5.1f} dBFS"
        )
    return sum(channels.values())


def write(path, x, dither=False):
    fixed = x.T.ravel() * 8388608
    if dither:
        fixed += (random.random(fixed.size) - random.random(fixed.size)) * (fixed != 0)
    assert np.isfinite(fixed).all() and abs(fixed).max() < 8388607
    pcm = np.rint(fixed).astype("<i4").view("u1").reshape(-1, 4)[:, :3]
    with wave.open(str(path), "wb") as f:
        f.setparams((2, 3, RATE, LENGTH, "NONE", "not compressed"))
        f.writeframes(pcm.tobytes())


def render(dest):
    drums()
    bottom()
    harmony()
    lead()
    finish()
    mix()
    audio = master()
    stems = dest / "stems"
    stems.mkdir(parents=True, exist_ok=True)
    write(dest / NAME, audio, True)
    for part in PARTS:
        write(stems / (part + ".wav"), channels[part[3:]])
    with (dest / "beats.csv").open("w", newline="") as stream:
        rows = csv.writer(stream)
        rows.writerow(("beat", "sample", "seconds", "frame_60fps", "nearest_frame", "accent"))
        for beat in range(49):
            frame = beat * DURATION * 60
            accent = (
                "bass"
                if beat in HEAVY
                else "backbeat" if beat in BACK else "logo" if beat == 44 else "end" if beat == 48 else ""
            )
            rows.writerow((beat, beat * STEP, f"{beat*DURATION:.5f}", f"{frame:.4f}", int(frame + 0.5), accent))


def read(path):
    with wave.open(str(path), "rb") as f:
        fmt = (f.getnchannels(), f.getsampwidth(), f.getframerate(), f.getnframes())
        assert fmt == (2, 3, RATE, LENGTH), (path.name, fmt)
        packed = np.frombuffer(f.readframes(LENGTH), np.uint8).astype("i4").reshape(-1, 3)
    raw = ((packed[:, 0] << 8) | (packed[:, 1] << 16) | (packed[:, 2] << 24)) >> 8
    return raw.reshape(-1, 2).T / 8388608


def check(dest):
    """Check the decoded WAVs. Sample zero, all picture accents and the end matter."""
    x = read(dest / NAME)
    seconds = LENGTH / RATE
    loudness, span, peak = meter(x)
    print(f"{seconds:.5f} s, {LENGTH} samples/channel, {60/DURATION:.6f} BPM")
    print(f"Integrated {loudness:.1f} LUFS, range {span:.1f} LU, {peak:.1f} dBTP")
    assert -15 <= loudness <= -13 and peak <= -1.3
    mono_loss = db(np.sqrt(2) * np.linalg.norm(x.mean(axis=0)) / np.linalg.norm(x))
    print(f"L/R correlation {np.corrcoef(x)[0,1]:.3f}, mono fold {mono_loss:.2f} dB")
    assert mono_loss > -1.5
    f, p = dsp.welch(x, RATE, nperseg=16384)
    p = p.mean(axis=0) * (f[1] - f[0])
    print("Hz band, RMS dBFS, power share")
    edges = (0, 25, 45, 90, 180, 360, 720, 1440, 2880, 5760, 11520, 20000, 24000)
    for lo, hi in pairwise(edges):
        band = p[(f >= lo) & (f < hi)].sum()
        print(f"{lo:5d}–{hi:5d}   {db(np.sqrt(band)):5.1f}   {100*band/p.sum():6.2f}%")
    beat_rms = db(np.sqrt((x.reshape(2, 48, STEP) ** 2).mean(axis=(0, 2))))
    print("Beat RMS dBFS, 4 per bar")
    print(np.round(beat_rms, 1).reshape(-1, 4))
    assert np.all(np.diff(beat_rms[44:]) < 0)
    last = db(np.sqrt((x[:, -4800:] ** 2).mean()))
    print(f"Final 100 ms RMS {last:.1f} dBFS")
    assert last < -65 and np.count_nonzero(x[:, -480:]) == 0

    # Compare the actual waveforms on disk with the editorial grid. The attack
    # of an acoustic-style envelope takes time to rise from its first sample.
    residual = x.copy()
    for part in PARTS:
        track = read(dest / "stems" / (part + ".wav"))
        residual -= track
        tests = {
            "Kick": (HEAVY, 0.25, 96),
            "Backbeat": (BACK, 0.17, 96),
            "Bass": (HEAVY, 0.012, 192),
            "Signature": ((44,), 0.10, 96),
        }
        if part[3:] not in tests:
            continue
        accents, threshold, limit = tests[part[3:]]
        offsets = []
        for q in accents:
            hit = abs(track[:, q * STEP : q * STEP + limit]).max(axis=0)
            assert hit.max() > threshold, (part, q)
            offsets.append(np.argmax(hit > threshold))
        print(f"{part} {len(offsets)} attacks, threshold reached within " f"{1000*max(offsets)/RATE:.2f} ms")
        if part[3:] == "Signature":
            assert np.count_nonzero(track[:, : 44 * STEP]) == 0
    print(f"Peak null residual {db(abs(residual).max()):.1f} dBFS")
    assert abs(residual).max() < 1.0e-6


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--out", type=Path, default=ROOT)
    ap.add_argument("--check", action="store_true", help="Check existing files only")
    args = ap.parse_args()
    if not args.check:
        render(args.out)
    check(args.out)
