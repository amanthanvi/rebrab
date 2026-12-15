#!/usr/bin/env python3
# Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""Slipstream, 16 bars of original synthesized music for Rebrab.

Render with Python 3.11 + NumPy + SciPy. FFmpeg measures BS.1770 loudness.
No samples, soundfonts, recorded instruments, MIDI files or external media.
"""

from __future__ import annotations

import argparse
import re
import subprocess
import wave
from pathlib import Path

import numpy as np
from scipy import ndimage, signal

SR = 48000
BEAT = 60 / 150
BAR = BEAT * 4
END = 16 * BAR
N = round(END * SR)
TAU = 2 * np.pi
rng = np.random.default_rng(10374691)
buses = {
    name: np.zeros((2, N)) for name in ("Pulse", "Snap", "Grain", "Foundation", "Velvet", "Prism", "Wire", "Air")
}
kicks = []


def hz(midi):
    return 440 * 2 ** ((midi - 69) / 12)


def loc(bar, step=0):
    """1-based bar and zero-based sixteenth within the bar."""
    return ((bar - 1) * 16 + step) * BEAT / 4


def time(d):
    return np.arange(round(SR * d)) / SR


def smooth(x):
    s = np.clip(x, 0, 1)
    return s * s * (3 - 2 * s)


def gate(t, a, hold, rel):
    return smooth(t / a) * smooth((hold + rel - t) / rel)


def sine(cycles):
    return np.sin(TAU * cycles)


def filt(x, f, kind="low", order=2):
    return signal.sosfilt(signal.butter(order, f, kind, fs=SR, output="sos"), x)


def noise(t, lo, hi, order=2):
    # Scale by bandwidth, avoiding per-hit normalization for consistent dynamics.
    return filt(rng.standard_normal(t.shape), [lo, hi], "bandpass", order) / np.sqrt(2 * (hi - lo) / SR)


def pan(pos):
    return np.array([[np.sqrt(1 - pos)], [np.sqrt(1 + pos)]])


def paint(bus, onset, x, amount=1, pos=0):
    j = round(onset * SR)
    n = min(N - j, x.shape[-1])
    if n <= 0 or j < 0:
        raise ValueError((bus, onset))
    buses[bus][:, j : j + n] += pan(pos) * amount * x[..., :n]


def send(x, delay, gain, opposite=False):
    j = round(delay * SR)
    return np.pad((x[::-1] if opposite else x)[:, :-j] * gain, ((0, 0), (j, 0)))


def space(x, decay, predelay, amount, low=260, high=7200, spread=1):
    """Sparse early reflections into a diffusion tail made from band-limited noise."""
    mono = filt(x.mean(axis=0), [low, high], "bandpass")
    t = time(decay)
    out = np.zeros_like(x)
    for c in range(2):
        ir = rng.normal(size=t.shape) * np.exp(-7 * t / decay) * smooth(t / 0.026)
        ir = filt(ir, 8500)
        ir = ir / np.linalg.norm(ir)
        ir += noise(t, 600, 2800) * np.exp(-5 * t / decay) * smooth(t / 0.018) * 0.008
        for ms, amp in [(3, 0.26), (11, -0.19), (24, 0.18), (43, -0.12)]:
            ir[round((ms + rng.uniform(-1.5, 1.5)) * SR / 1000)] += amp
        j = round(predelay * SR)
        out[c, j:] = signal.oaconvolve(mono, ir)[: N - j]
    return amount * (out * spread + out.mean(axis=0) * (1 - spread))


def kick(s, amp=1.0, pitch=50, size=1.0):
    kicks.append((s, amp))
    t = time(0.40 * size)
    q = t / size
    phi = pitch * t + 100 * 0.021 * (1 - np.exp(-q / 0.021)) + 540 * 0.002 * (1 - np.exp(-q / 0.002))
    body = np.tanh(1.65 * (sine(phi) + 0.055 * sine(2 * phi) * np.exp(-q / 0.10)))
    body *= (1 - smooth((q - 0.13) / 0.22)) * np.exp(-q / 0.172)
    tick = (0.24 * noise(t, 1200, 6800) + 0.08 * sine(t * 1800)) * np.exp(-q / 0.0033)
    paint("Pulse", s, (body + tick) * smooth(t / 0.00023), 0.535 * amp)


def snap(s, amp=1, tight=1, pos=0):
    t = time(0.38 * tight)
    q = t / tight
    head = sine(171 * t + 0.84 * (1 - np.exp(-q / 0.009))) * np.exp(-q / 0.058)
    head += 0.45 * sine(331 * t + 1.3 * (1 - np.exp(-q / 0.006))) * np.exp(-q / 0.029)
    sheets = sum(
        np.where(q > start, np.exp(-(q - start) / decay), 0) * level
        for start, decay, level in [
            (0, 0.0035, 1.05),
            (0.008, 0.0033, 0.65),
            (0.014, 0.004, 0.92),
            (0.021, 0.029, 0.7),
        ]
    )
    core = noise(t, 850, 4900) * sheets
    edge = noise(t, 4200, 12600) * (0.9 * np.exp(-q / 0.026) + 0.17 * np.exp(-q / 0.080))
    fizz = noise(t, 1500, 2400) * np.exp(-q / 0.080)
    dry = 0.35 * head + 0.236 * core + 0.142 * edge + 0.053 * fizz
    paint("Snap", s, 0.79 * np.tanh(1.48 * dry) * gate(q, 0.00048, 0.3, 0.08), amp, pos)
    for p in [-0.68, 0.68]:
        skin = noise(t, 900, 6700) * np.exp(-q / 0.046) * gate(q, 0.001, 0.17, 0.04)
        paint("Snap", s + rng.uniform(0.007, 0.017), skin, 0.071 * amp, p)


def tick(s, amp, pos, length=0.026, airy=False):
    t = time(length * 8)
    # Tiny inharmonic metal plates and paper, high-passed to leave the melody clear.
    phases = rng.uniform(size=5)
    ring = sum(sine(f * t + p) for f, p in zip((4622, 5909, 6475, 8170, 9988), phases)) * 0.24
    x = noise(t, 5450 if airy else 6400, 14500, 3) + 0.44 * ring
    env = np.exp(-t / length) * gate(t, 0.005 if airy else 0.00032, length * 5, length * 3)
    paint("Grain", s, x * env, 0.110 * amp, pos)


def rim(s, amp, pos, tone=1):
    t = time(0.105)
    q = t * tone
    x = sum(
        sine(q * f) * np.exp(-q / r) * a
        for f, r, a in [(916, 0.015, 0.80), (1479, 0.011, 0.47), (2026, 0.009, 0.37), (2933, 0.004, 0.29)]
    )
    x += 0.4 * noise(t, 700, 5200) * np.exp(-q / 0.006)
    paint("Grain", s, x * gate(t, 0.00045, 0.071, 0.034), 0.16 * amp, pos)


def foundation(s, note, d, amp=1, slide=None):
    """Mono sub with a short pitch drop, midrange saturation and optional glide."""
    t = time(d + 0.056)
    f = hz(note)
    phase = f * t + 0.20 * (1 - np.exp(-t / 0.013))
    if slide:
        g = min(d * 0.65, 0.088)
        duration = np.clip(t - d + g, 0, g)
        phase += (hz(slide) - f) * (0.5 * duration**2 / g + np.clip(t - d, 0, None))
    plink = 0.26 * sine(3 * phase - 0.05) * np.exp(-t / 0.135)
    plink += 0.115 * sine(5 * phase) * np.exp(-t / 0.060) + 0.05 * sine(7 * phase) * np.exp(-t / 0.041)
    x = sine(phase) + 0.405 * sine(2 * phase + 0.07) + plink
    x = np.tanh(1.3 * x) * (0.73 + 0.27 * np.exp(-t / 0.255))
    paint("Foundation", s, x * gate(t, 0.008, d, 0.056), amp * 0.293)


def velvet(s, notes, d, amp=1, swell=0.12, tail=0.3):
    """A struck electric tine plus two breathing, detuned reed stops."""
    t = time(d + tail)
    for j, n in enumerate(notes):
        f = hz(n)
        pos = [-0.29, 0.34, -0.56, 0.19, 0.48, -0.12][j]
        a = 0.89**j
        slow = rng.uniform(0.22, 0.45)
        ph = f * t + 0.0018 * f * (1 - np.exp(-t / 0.6)) + 0.04 * sine(t * slow)
        index = 0.34 * np.exp(-t / 0.14) + 0.04
        key = sine(ph + index * sine(2 * ph)) + 0.26 * sine(2 * ph + 0.1) * np.exp(-t / 0.33)
        key += 0.11 * sine(5.013 * ph) * np.exp(-t / 0.143)
        key *= np.exp(-t / 0.64) * gate(t, 0.006, d, tail)
        paint("Velvet", s + j * 0.004, key, 0.067 * amp * a, pos)
        for side in [-1, 1]:
            theta = rng.uniform()
            p = t * f * 2 ** (side * rng.uniform(3.1, 6.6) / 1200) + theta
            p += 0.038 * np.sin(TAU * (0.54 + side * 0.078) * t + theta) + 0.01 * sine(1.26 * t)
            body = (
                sine(p)
                + 0.38 * sine(2 * p + 0.12)
                + 0.22 * sine(3 * p + 0.29)
                + 0.12 * sine(4 * p)
                + 0.084 * sine(5 * p)
                + 0.04 * sine(6 * p)
            )
            body *= gate(t, swell, d, tail) * (0.85 + 0.15 * np.exp(-t / 1.12))
            paint("Velvet", s, body, 0.036 * amp * a, side * 0.91)


def glass(s, note, amp=1, length=0.32, pos=0, reverse=False):
    """Glassy pluck with a hard felt exciter and slightly stretched upper modes."""
    f = hz(note)
    t = time(length * 3.4)
    ph = t * f + 0.038 * (1 - np.exp(-t / 0.005)) + 0.015 * sine(4.6 * t)
    mod = (0.135 + 0.16 * amp) * np.exp(-t / 0.063) * sine(2.005 * ph + 0.17)
    tone = sine(ph + mod) * np.exp(-t / (length * 0.76))
    tone += 0.33 * sine(2.002 * ph + 0.05) * np.exp(-t / (length * 0.45))
    tone += 0.23 * sine(3.001 * ph - 0.15) * np.exp(-t / (length * 0.34))
    tone += 0.175 * sine(4.15 * ph) * np.exp(-t / (length * 0.093))
    tone += 0.095 * sine(5.86 * ph + 0.13) * np.exp(-t / (length * 0.098))
    tone += 0.06 * sine(8.63 * ph) * np.exp(-t / (length * 0.029))
    tone += 0.33 * sine(0.5 * ph - 0.07) * np.exp(-t / (length * 0.59))
    tone += 0.22 * noise(t, 1650, 8100) * np.exp(-t / 0.009)
    tone *= gate(t, 0.0012, length * 2.5, length * 0.9)
    if reverse:
        paint("Air", s - len(t) / SR, tone[::-1], amp * 0.12, pos)
    else:
        paint("Prism", s, tone, amp * 0.182 * (660 / f) ** 0.13, pos)
        # Slightly delayed sympathetic octave, wide without inverting either speaker.
        halo = sine(ph * 1.003 + 0.12) * np.exp(-t / length) * gate(t, 0.022, length * 2.5, length * 0.9)
        paint("Prism", s + 0.012, halo, amp * 0.051, -0.72 if pos >= 0 else 0.72)


def wire(s, n, amp, pos):
    t = time(0.39)
    f = hz(n)
    p = f * t + 0.026 * (1 - np.exp(-t / 0.01))
    x = sine(p) + 0.47 * sine(2 * p + 0.12) + 0.24 * sine(3 * p)
    x += (0.3 * sine(4 * p) + 0.25 * sine(6.005 * p) + 0.21 * sine(7 * p)) * np.exp(-t / 0.029)
    x += 0.18 * noise(t, 1100, 7300) * np.exp(-t / 0.0065)
    paint("Wire", s, x * np.exp(-t / 0.070) * gate(t, 0.0015, 0.265, 0.125), 0.143 * amp, pos)


def air(s, duration, amp, up=True):
    """Two channels of filtered air crossing in opposite directions."""
    t = time(duration)
    u = t / duration
    env = (u**2.5) * gate(t, 0.01, duration - 0.022, 0.022)
    for side in [-1, 1]:
        x = noise(t, 430, 2350) * (1 - u) + noise(t, 2600, 11600) * (0.18 + 0.60 * u)
        x += 0.13 * sine(480 * t * 2 ** (u * 1.325))
        x *= env
        paint("Air", s, x if up else x[::-1], 0.086 * amp, side * 0.85)


def impact(s, amp=1):
    t = time(1.35)
    x = sine(37 * t + 4.7 * (1 - np.exp(-t / 0.10)))
    paint("Air", s, x * gate(t, 0.015, 0.64, 0.71) * np.exp(-t / 0.36), 0.172 * amp)
    air(s, 1.3, amp * 0.67, False)


def harmony():
    # Gmaj9 • A13sus • Bm9 • Aadd9 • Dmaj9/F# • Gmaj9 • Bm9 • F#m7/A.
    # A second pass lifts the top voices, leading through G and A to a D6/9.
    voicings = {
        1: [55, 62, 66, 69, 71],
        2: [57, 64, 67, 71, 74],
        3: [50, 57, 61, 66, 71],
        4: [52, 57, 61, 64, 71],
        5: [50, 57, 61, 64, 69],
        6: [50, 55, 59, 66, 69],
        7: [54, 57, 62, 66, 73],
        8: [52, 57, 61, 66, 69],
        9: [55, 59, 62, 66, 69],
        10: [52, 57, 62, 66, 71],
        11: [50, 57, 61, 66, 74],
        12: [50, 57, 61, 64, 69],
        13: [50, 55, 59, 66, 69],
        14: [52, 55, 57, 62, 71],
    }
    for b, ns in voicings.items():
        d = {1: 1.35, 2: 1.09, 8: 1.04, 13: 1.41, 14: 0.70}.get(b, 1.36)
        a = {1: 0.79, 2: 0.78, 13: 1.10, 14: 0.97}.get(b, 1.0)
        velvet(loc(b), ns, d, a, 0.33 if b < 3 else 0.094, 0.24 if b in (2, 8, 14) else 0.35)
    velvet(loc(14, 8), [52, 55, 57, 61, 69], 0.225, 1.06, 0.064, 0.135)
    velvet(loc(15), [50, 57, 62, 66, 71, 76], 0.64, 1.03, 0.092, 1.92)

    # Small alternating answers in the stereo field.
    for b in range(5, 15):
        ns = voicings[b]
        events = [(2, 1), (5, 3), (7, 2), (10, 4), (13, 3), (15, 1)]
        if b in (6, 10, 12):
            events = [(1, 2), (3, 4), (6, 3), (9, 2), (10, 1), (14, 3)]
        if b in (8, 14):
            events = [(2, 1), (5, 2), (7, 3), (9, 4)]
        for j, (slot, voice) in enumerate(events):
            wire(
                loc(b, slot) + (0.009 if slot % 2 else 0.002),
                ns[voice],
                [0.68, 0.90, 0.55, 0.87, 0.67, 0.48][j] * (1 if b >= 9 else 0.85),
                [-0.45, 0.45, -0.19, 0.51, -0.48, 0.18][j],
            )

    # (bar, left edge of note in sixteenths, MIDI root, length in sixteenths).
    ostinato = {
        1: [(0, 31, 7.2)],
        2: [(0, 33, 7.2), (8, 33, 2.0)],
        3: [(0, 35, 5.0), (6, 35, 2.3), (10, 47, 1.3), (12, 35, 3.0)],
        4: [(0, 33, 5.2), (7, 33, 3.2), (12, 40, 1.3), (14, 37, 1.6)],
        5: [(0, 30, 4.7), (6, 30, 2.1), (10, 42, 1.3), (12, 30, 2.5)],
        6: [(0, 31, 4.5), (6, 31, 2.1), (9, 38, 2.0), (12, 31, 2.0), (15, 33, 0.8)],
        7: [(0, 35, 5.1), (6, 35, 1.6), (9, 42, 1.9), (12, 35, 2.4)],
        8: [(0, 33, 3.3), (4, 33, 2.5), (8, 30, 2.3)],
        9: [(0, 31, 4.6), (6, 31, 2.3), (10, 43, 1.5), (12, 31, 2.7)],
        10: [(0, 33, 3.4), (5, 33, 1.8), (8, 40, 2.2), (11, 33, 2.2), (14, 37, 1.7)],
        11: [(0, 35, 5.0), (6, 35, 2.2), (9, 42, 1.3), (11, 47, 1.2), (13, 35, 2.6)],
        12: [(0, 30, 4.4), (6, 30, 1.4), (8, 38, 2.2), (11, 30, 2.4), (14, 33, 1.4)],
        13: [(0, 31, 6.7), (8, 31, 3.4), (12, 38, 3.2)],
        14: [(0, 33, 4.2), (5, 33, 2.0), (8, 33, 2.5)],
        15: [(0, 26, 8.1)],
    }
    for b, seq in ostinato.items():
        for slot, n, d in seq:
            dest = {(4, 14): 30, (7, 12): 33, (12, 14): 31}.get((b, slot))
            a = {1: 0.36, 2: 0.53, 15: 1.10}.get(b, 1 if slot == 0 else 0.89)
            foundation(loc(b, slot), n, d * 0.10, a, dest)


def melody():
    # The refrain keeps its high F#–A leap and E–D answer while the bass moves.
    # (sixteenth, MIDI note, accent, ring time)
    cells = {
        1: [(0, 78, 1.15, 0.53), (3, 81, 0.84, 0.30), (6, 76, 0.74, 0.34), (10, 74, 0.95, 0.54)],
        2: [(0, 71, 0.95, 0.42), (6, 69, 0.59, 0.22), (8, 73, 0.71, 0.24), (10, 76, 0.85, 0.25)],
        3: [
            (0, 78, 1.13, 0.44),
            (3, 83, 0.89, 0.31),
            (6, 81, 0.97, 0.32),
            (10, 78, 0.76, 0.39),
            (13, 73, 0.65, 0.20),
            (14, 74, 0.81, 0.26),
        ],
        4: [(0, 76, 0.97, 0.52), (6, 73, 0.80, 0.38), (10, 71, 0.83, 0.28), (12, 69, 0.66, 0.42)],
        5: [(0, 78, 1, 0.51), (3, 81, 0.83, 0.27), (6, 76, 0.91, 0.34), (10, 74, 0.84, 0.55)],
        6: [
            (0, 71, 0.99, 0.42),
            (5, 74, 0.60, 0.29),
            (7, 76, 0.73, 0.24),
            (10, 78, 0.93, 0.35),
            (14, 81, 0.63, 0.22),
        ],
        7: [(0, 83, 1, 0.48), (3, 81, 0.81, 0.29), (6, 78, 0.97, 0.35), (9, 76, 0.67, 0.26), (12, 74, 0.83, 0.37)],
        8: [(0, 73, 1, 0.42), (4, 69, 0.71, 0.28), (8, 66, 0.87, 0.39)],
        9: [
            (0, 78, 1.15, 0.38),
            (3, 81, 0.91, 0.29),
            (6, 76, 0.86, 0.31),
            (10, 74, 0.94, 0.36),
            (13, 71, 0.78, 0.22),
            (15, 74, 0.66, 0.20),
        ],
        10: [
            (0, 76, 1.02, 0.39),
            (3, 78, 0.72, 0.23),
            (6, 81, 0.99, 0.42),
            (11, 76, 0.84, 0.26),
            (14, 73, 0.76, 0.29),
        ],
        11: [
            (0, 78, 1.08, 0.45),
            (3, 83, 0.95, 0.27),
            (6, 81, 0.96, 0.32),
            (10, 78, 0.87, 0.39),
            (13, 73, 0.72, 0.19),
            (14, 74, 0.81, 0.26),
        ],
        12: [(0, 76, 1, 0.39), (3, 73, 0.66, 0.23), (5, 74, 0.79, 0.31), (8, 69, 0.86, 0.42), (12, 66, 0.69, 0.37)],
        13: [(0, 71, 0.93, 0.51), (6, 74, 0.92, 0.41), (10, 78, 0.91, 0.39), (14, 81, 0.68, 0.26)],
        14: [
            (0, 83, 0.96, 0.46),
            (4, 81, 0.77, 0.34),
            (6, 78, 0.78, 0.28),
            (8, 76, 0.89, 0.28),
            (10, 73, 0.72, 0.21),
        ],
        15: [(0, 74, 1.07, 0.77), (0, 81, 0.55, 0.58), (0.49, 78, 0.72, 0.71)],
    }
    for b, seq in cells.items():
        for j, (slot, n, amp, d) in enumerate(seq):
            pos = [0, 0.16, -0.12, 0.07, -0.15, 0.12][j]
            glass(loc(b, slot), n, amp, d, pos)
            if b in (3, 5, 7, 9, 10, 11, 13, 15) and slot in (0, 6):
                glass(loc(b, slot) + 0.008, n - 12, 0.43, d * 0.77, -pos)


def kit():
    beats = {
        1: [0],
        2: [0, 8, 10],
        3: [0, 6, 10, 12],
        4: [0, 7, 12, 14],
        5: [0, 6, 10, 12],
        6: [0, 6, 9, 12, 15],
        7: [0, 6, 9, 12],
        8: [0, 4, 8],
        9: [0, 4, 6, 10, 12],
        10: [0, 5, 8, 11, 14],
        11: [0, 4, 6, 9, 13],
        12: [0, 6, 8, 11, 14],
        13: [0, 8, 12],
        14: [0, 5, 8, 10],
        15: [0],
    }
    for b, slots in beats.items():
        for slot in slots:
            a = 1 if not slot else (0.86 if slot % 2 == 0 else 0.72)
            strength = {1: 0.59, 2: 0.63, 3: 1.10, 9: 1.10, 15: 1.06}.get(b, 1)
            kick(loc(b, slot), a * strength, 46 if b == 15 else 50, 1 if not slot else 0.81)

    for b in range(1, 15):
        if b in (1, 2):
            for slot in (6, 13) if b == 1 else (3, 6, 9, 10):
                rim(loc(b, slot), 0.49, 0.42 * (-1) ** slot, 0.92 + slot / 40)
            if b == 2:
                snap(loc(b, 8), 0.58, 0.78)
            continue
        if b in (8, 14):
            for j, slot in enumerate([4, 7, 8, 9.5, 10, 11]):
                snap(loc(b, slot), [0.56, 0.28, 0.87, 0.38, 0.48, 0.65][j], 0.53, (j % 2 - 0.5) * 0.56)
                rim(loc(b, slot), 0.46, (j % 2 - 0.5) * 0.74, 1.0 + j * 0.10)
        else:
            snap(loc(b, 8) + 0.006, 0.94 if b != 13 else 0.75)
            if b in (4, 6, 7, 9, 10, 11, 12):
                snap(loc(b, 14 if b % 2 else 15) + 0.004, 0.33, 0.62, -0.31)
            if b in (9, 10, 11, 12):
                snap(loc(b, 4) + 0.003, 0.41, 0.65, 0.24)
                rim(loc(b, 12), 0.74, 0.27, 0.94)

        end = 12 if b in (8, 14) else 16
        for step in range(0, end, 2):
            upbeat = step % 4 == 2
            if b in (3, 13) and not upbeat:
                continue
            long = step in (6, 14) and b in (4, 6, 7, 9, 10, 11, 12)
            length = 0.059 if long else (0.023 if upbeat else 0.015)
            amount = rng.uniform(0.71, 0.93) if upbeat else rng.uniform(0.37, 0.52)
            tick(loc(b, step) + 0.003, amount, 0.33 if upbeat else -0.18, length, long)
        if b in (5, 6, 7, 9, 10, 11, 12, 14):
            for step in range(1, end, 2):
                if b < 9 and step % 4 != 3:
                    continue
                tick(
                    loc(b, step) + rng.uniform(0.008, 0.016),
                    rng.uniform(0.16, 0.38),
                    rng.uniform(-0.68, -0.22),
                    rng.uniform(0.012, 0.023),
                    True,
                )
        for j, step in enumerate([3, 7, 11, 14] if b % 2 else [2, 5, 10, 15]):
            if step < end and (b + step) % 3 != 1:
                rim(loc(b, step) + 0.005, [0.73, 0.48, 0.62, 0.47][j], -0.44 if j % 2 else 0.48, 0.85 + 0.20 * j)


def effects():
    for b in [3, 9, 15]:
        impact(loc(b), 0.69 if b != 15 else 0.60)
        glass(loc(b) - 0.022, 78 if b == 3 else 74, 0.56, 0.21, 0.24, True)
        glass(loc(b) - 0.040, 81, 0.39, 0.29, -0.42, True)
    for b in [2, 8, 14]:
        air(loc(b, 1), 1.09, 0.79)
        air(loc(b, 12.5), 0.33, 0.36)
    for b in [5, 7, 11, 13]:
        air(loc(b) - 0.48, 0.48, 0.38)
        air(loc(b), 0.57, 0.28, False)
    for b in [3, 5, 9, 11, 15]:
        tick(loc(b), 0.78, -0.36, 0.157, True)
    for b in [8, 14]:
        # Acceleration into the hard cut, ending at beat four.
        for i in range(6):
            tick(loc(b, 9 + i * 0.50), 0.43 + 0.08 * i, -0.58 + 0.21 * i, 0.018)


def process():
    # Soft ducking. Leave a short attack on the syncopated bass at each kick.
    contour = np.zeros(N)
    for s, amount in kicks:
        t = time(0.29)
        j = round(s * SR)
        dip = smooth(t / 0.002) * np.exp(-np.maximum(0, t - 0.026) / 0.069) * smooth((0.29 - t) / 0.075)
        contour[j : j + len(t)] = np.maximum(contour[j : j + len(t)], dip * min(1, amount))
    for key, depth in [("Foundation", 0.72), ("Velvet", 0.32), ("Prism", 0.08), ("Wire", 0.14), ("Air", 0.46)]:
        buses[key] *= 1 - depth * contour
    # Band allocation, dry/wet returns and stereo throws per group. Each stem
    # carries its own returns for a straight, sample-aligned mix in an editor.
    for key, (lo, hi) in {
        "Pulse": (28, 10500),
        "Snap": (125, 16000),
        "Grain": (540, 16600),
        "Foundation": (27, 2100),
        "Velvet": (135, 8200),
        "Prism": (215, 13000),
        "Wire": (270, 7500),
        "Air": (29, 16500),
    }.items():
        buses[key] = filt(buses[key], [lo, hi], "bandpass")
    for key, rt, pre, amt in [
        ("Snap", 0.68, 0.009, 0.25),
        ("Grain", 0.34, 0.006, 0.14),
        ("Velvet", 1.5, 0.022, 0.27),
        ("Prism", 1.84, 0.024, 0.35),
        ("Wire", 0.72, 0.012, 0.27),
        ("Air", 1.56, 0.018, 0.26),
    ]:
        x = buses[key]
        if key in ("Prism", "Wire"):
            feed = filt(x, [500, 4300], "bandpass")
            if key == "Prism":
                x += send(feed, 0.30, 0.18, True) * pan(-0.69)
                x += send(feed, 0.60, 0.091) * pan(0.73)
                x += send(feed, 0.90, 0.041, True) * pan(-0.49)
            else:
                x += send(feed, 0.20, 0.16, True)
        x += space(x, rt, pre, amt, spread=1.18)
    # Pull the band back at the end of each ascent. Leave a quieter reverse
    # glint right before the next attack. End the final chord at digital zero.
    t = np.arange(N) / SR
    window = smooth((END - 0.035 - t) / 0.55)
    window *= smooth((END - 1.1 - t) / 1.15) * 0.34 + 0.66
    for b in [2, 8, 14]:
        start, stop = loc(b, 11.16), loc(b, 16)
        window *= 1 - 0.93 * smooth((t - start) / 0.086) * smooth((stop - t) / 0.052)
    for k in buses:
        buses[k] *= window if k != "Air" else smooth((END - 0.035 - t) / 0.55)


def measure(x):
    # The only FFmpeg input is locally rendered PCM. Select just integrated
    # loudness, loudness range and true peak from the meter's summary.
    result = subprocess.run(
        [
            "ffmpeg",
            "-hide_banner",
            "-nostats",
            "-loglevel",
            "info",
            "-f",
            "f32le",
            "-ar",
            str(SR),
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
    return tuple(float(re.search(r"\b" + s + r":\s*(-?[.0-9]+)", summary)[1]) for s in ("I", "LRA", "Peak"))


def db(x):
    return 20 * np.log10(np.maximum(1.0e-10, x))


def linear(x):
    return 10 ** (x / 20)


def master(target=-14):
    raw = sum(buses.values())
    # Short, linked RMS compressor. Apply a common envelope across stems.
    power = ndimage.uniform_filter1d((raw**2).mean(axis=0), int(0.078 * SR))
    over = np.maximum(0, db(np.sqrt(np.maximum(0, power))) + 17.0)
    curve = ndimage.uniform_filter1d(over, int(0.032 * SR))
    shape = linear(-curve * 0.32)
    staged = raw * shape
    measured, _, _ = measure(staged)
    gain = target - measured
    linked = np.abs(staged).max(axis=0)
    ahead = ndimage.maximum_filter1d(linked, round(0.020 * SR) + 1)
    for _ in range(4):
        # Look-ahead is longer than the smoothing window's half-length.
        reduction = np.minimum(0, -1.54 - db(ahead) - gain)
        ev = shape * linear(gain + ndimage.uniform_filter1d(reduction, round(0.015 * SR)))
        out = raw * ev
        lu, _, tp = measure(out)
        if abs(lu - target) <= 0.1:
            break
        gain += target - lu
    if tp > -1.20:
        ev *= linear(-1.20 - tp)
    print(f"Limiter maximum reduction {-reduction.min():.2f} dB")
    for key in buses:
        buses[key] *= ev
    return sum(buses.values())


def export(path, x, dither=False):
    scaled = (x.T * 8388608).reshape(-1)
    if dither:
        d = rng.random(len(scaled)) - rng.random(len(scaled))
        scaled += d * (scaled != 0)
    pcm = np.rint(scaled).astype("<i4")
    assert np.isfinite(x).all() and pcm.min() >= -8388608 and pcm.max() <= 8388607
    payload = pcm.view(np.uint8).reshape(-1, 4)[:, :3].tobytes()
    with wave.open(str(path), "wb") as stream:
        stream.setnchannels(2)
        stream.setsampwidth(3)
        stream.setframerate(SR)
        stream.writeframes(payload)


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("output", type=Path, help="Output directory for the score and optional stems")
    ap.add_argument("--stems", action="store_true", help="Write all eight aligned 24-bit stems")
    args = ap.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    harmony()
    melody()
    kit()
    effects()
    process()
    out = master()
    lufs, span, peak = measure(out)
    print(f"Integrated {lufs:.1f} LUFS, range {span:.1f} LU, true peak {peak:.1f} dBTP")
    export(args.output / "Slipstream.wav", out, True)
    if args.stems:
        (args.output / "stems").mkdir(exist_ok=True)
    for i, (name, track) in enumerate(buses.items(), 1):
        print(f"{name:12s} RMS {db(np.mean(track**2) ** 0.5):5.1f} dBFS, peak {db(np.abs(track).max()):5.1f} dBFS")
        if args.stems:
            export(args.output / "stems" / f"{i:02d} {name}.wav", track)
