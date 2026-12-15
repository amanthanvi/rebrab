#!/usr/bin/env python3
# Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""Check the delivered WAV and optional aligned stems, then write the edit grid."""

import argparse
import csv
import wave
from itertools import pairwise
from pathlib import Path

import numpy as np
from compose import BAR, BEAT, SR, N, db, measure
from scipy import signal


def read(path):
    with wave.open(str(path), "rb") as f:
        assert (f.getnchannels(), f.getframerate(), f.getsampwidth(), f.getnframes()) == (2, SR, 3, N)
        b = np.frombuffer(f.readframes(N), np.uint8).reshape(-1, 3).astype(np.int32)
    raw = ((b[:, 0] << 8) | (b[:, 1] << 16) | (b[:, 2] << 24)) >> 8
    return raw.reshape(-1, 2).T / 8388608


def levels(x):
    left, right = x
    print(
        f"Stereo correlation {np.corrcoef(left, right)[0, 1]:.3f}, "
        f"mono fold {db(np.linalg.norm(x.mean(axis=0)) * np.sqrt(2) / np.linalg.norm(x)):.2f} dB"
    )
    freqs, spectrum = signal.welch(x, SR, nperseg=16384)
    bounds = (0, 25, 45, 90, 180, 360, 720, 1440, 2880, 5760, 11520, 20000, 24000)
    print("Frequency band    RMS dBFS    share")
    spectrum = spectrum.mean(axis=0) * (freqs[1] - freqs[0])
    for lo, hi in pairwise(bounds):
        band = spectrum[(freqs >= lo) & (freqs < hi)].sum()
        print(f"{lo:5d}–{hi:5d} Hz    {db(band**0.5):6.1f}    {100 * band / spectrum.sum():6.2f}%")
    bar = x.reshape(2, 16, -1)
    print("Per-bar RMS dBFS", np.round(db((bar**2).mean(axis=(0, 2)) ** 0.5), 1))
    print("Final 10 ms silence", np.max(np.abs(x[:, -480:])) == 0)
    assert np.max(np.abs(x[:, -480:])) == 0


def rhythm(x):
    # Novelty at 5 ms resolution, independent of the generator's event table.
    # Give the first attack the same pre-onset reference as the others.
    lead = SR // 20
    _, t, z = signal.stft(np.pad(x.mean(axis=0), (lead, 0)), SR, nperseg=1440, noverlap=1200)
    t -= lead / SR
    novelty = np.clip(np.diff(np.log1p(abs(z) * 90), axis=1), 0, None).mean(axis=0)
    autocorr = signal.correlate(novelty - novelty.mean(), novelty - novelty.mean())
    lags = np.arange(round(200 * 60 / 180), round(200 * 60 / 120))
    lag = lags[np.argmax(autocorr[len(novelty) - 1 + lags])]
    print(f"Measured onset periodicity {200 * 60 / lag:.2f} BPM")
    assert abs(200 * 60 / lag - 150) < 2
    attacks = []
    for b in range(15):
        s = b * BAR
        # First rise in a 60 ms region centered on each bar. STFT windows
        # overlap attacks, so use the window midpoint to locate the peak.
        region = np.flatnonzero(abs(t[:-1] - s) < 0.030)
        peak = region[np.argmax(novelty[region])]
        attacks.append(round((t[peak] + 0.0025 - s) * 1000, 1))
        assert novelty[peak] > np.percentile(novelty, 90)
    print("Bar attacks vs grid (ms)", attacks)
    assert max(map(abs, attacks)) <= 15


def cue_grid(folder):
    with (folder / "beats.csv").open("w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["bar", "beat", "seconds", "frame_60fps", "sample_48k"])
        for q in range(64):
            w.writerow([q // 4 + 1, q % 4 + 1, f"{q * BEAT:.3f}", q * 24, q * 19200])


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("folder", type=Path, help="Output directory from compose.py")
    folder = cli.parse_args().folder
    audio = read(folder / "Slipstream.wav")
    lufs, lra, tp = measure(audio)
    print(f"48kHz 24-bit stereo PCM, {N} frames, {N / SR:.3f} seconds")
    print(f"{lufs:.1f} LUFS, {lra:.1f} LU range, {tp:.1f} dBTP")
    assert -15 <= lufs <= -13 and tp <= -1.0
    levels(audio)
    rhythm(audio)
    stems = list((folder / "stems").glob("*.wav"))
    if stems:
        assert len(stems) == 8
        err = audio - sum(read(s) for s in stems)
        print(f"Sum of stems vs master, maximum null residual {db(abs(err).max()):.1f} dBFS")
        assert abs(err).max() < 1e-6
    cue_grid(folder)
