"""Composite plates into individual frames for inspection or encoding.
Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import argparse
import time
from concurrent.futures import ProcessPoolExecutor
from functools import lru_cache
from pathlib import Path

import numpy as np
from desktop import demonstration
from graphics import Stage
from lockup import ending
from PIL import Image
from search import find
from timing import FRAMES, frame_no, music, s


def one(a, t, n):
    if t < 15.08:
        demonstration(a, t, n)
    elif t < 18.56:
        a.studio()
        a.overlay("keys", n)
        a.lens(0.4)
    elif t < 32.55:
        find(a, t, n)
        if t >= 31.22:
            a.overlay("finale", n, s(t, 31.22, 31.635))
    else:
        ending(a, t, n)
    if a.c.getSaveCount() != 1:
        raise RuntimeError("Unbalanced transform stack")
    return a.pixels


def samples(b):
    # Cycles integrates a 155-degree shutter on the physical sets.
    # Sample the vector section at subframe positions for the same exposure.
    # Use more positions when the pointer, icons or camera cross the screen.
    if b < 3.295 or 14.997 < b < 18.55 or 32.56 < b < 40.52 or b > 44.61:
        return 1
    # A cursor edge can travel 40 UHD pixels during a single shutter.
    # One exposure per crossed pixel avoids banding along its white rim.
    if any(
        start < b < end
        for start, end in [
            (4.763, 5.768),
            (6.311, 7.395),
            (10.987, 11.796),
            (12.311, 13.303),
            (14.119, 14.857),
            (18.864, 19.595),
            (27.788, 28.561),
            (31.033, 31.808),
        ]
    ):
        return 41
    if any(
        start < b < end
        for start, end in [
            (3.299, 4.71),
            (4.619, 5.75),
            (6.12, 8.194),
            (8.77, 9.175),
            (10.35, 12.011),
            (12.182, 13.292),
            (13.555, 14.968),
            (18.856, 19.967),
            (21.554, 22.768),
            (23.871, 24.278),
            (24.465, 24.957),
            (27.59, 29.535),
            (30.44, 32.235),
            (40.92, 41.938),
        ]
    ):
        return 19
    return 5


@lru_cache(maxsize=3)
def exposure_tables(count):
    # Sum linear-light exposures before encoding back to sRGB. Individual
    # code values map to and from this range with exact round-trips.
    value = np.arange(256, dtype=np.float64) / 255
    linear = np.where(value <= 0.04045, value / 12.92, ((value + 0.055) / 1.055) ** 2.4)
    scale = 8191
    to_linear = np.rint(linear * scale).astype("uint16")
    value = np.arange(scale * count + 1, dtype=np.float64) / (scale * count)
    srgb = np.where(value <= 0.0031308, value * 12.92, 1.055 * value ** (1 / 2.4) - 0.055)
    to_srgb = np.rint(255 * srgb).clip(0, 255).astype("uint8")
    if not np.array_equal(to_srgb[to_linear.astype("uint32") * count], np.arange(256)):
        raise ArithmeticError("The shutter changes a stationary color")
    return to_linear, to_srgb


def exposure(stage, n, count=None):
    count = count or samples(music(n))
    if count == 1:
        return one(stage, music(n), n)
    if stage.scale < 2:
        count = 2 * round((count - 1) * stage.scale * 0.25) + 1
    to_linear, to_srgb = exposure_tables(count)
    total = np.zeros_like(stage.pixels, dtype="uint32")
    for i in range(count):
        t = music(n + 0.43 * ((i + 0.5) / count - 0.5))
        total += to_linear[one(stage, t, n)]
    return to_srgb[total]


def setup(job, tall, side, take, proxies):
    global stage
    stage = Stage(job, tall, side, take, proxies)


def write_frame(spec):
    n, out, instant = spec
    frame = exposure(stage, n, 1 if instant else None)
    if frame[..., 3].min() != 255:
        raise ValueError(f"Uncovered pixel at frame {n}")
    image = Image.fromarray(frame).convert("RGB")
    dest = out / f"{n:04d}.png"
    tmp = dest.with_suffix(".part")
    image.save(tmp, format="PNG", compress_level=1)
    tmp.replace(dest)
    return n


def compose(job, out, tall, side, take, frames, workers=1, proxies=False, instant=False):
    out.mkdir(parents=True, exist_ok=True)
    start = time.monotonic()
    stage_args = (job, tall, side, take, proxies)
    specs = [(n, out, instant) for n in frames]
    if not specs:
        return
    if workers <= 1:
        setup(*stage_args)
        for spec in specs:
            write_frame(spec)
    else:
        with ProcessPoolExecutor(max_workers=workers, initializer=setup, initargs=stage_args) as pool:
            for i, n in enumerate(pool.map(write_frame, specs, chunksize=4), 1):
                if i % 60 == 0:
                    print(f"Composited {i}/{len(specs)}", flush=True)
    print(len(specs), "frames in", round(time.monotonic() - start, 1), "s", flush=True)


def cli():
    p = argparse.ArgumentParser()
    p.add_argument("job", type=Path)
    p.add_argument("--take", type=Path)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--tall", action="store_true")
    p.add_argument("--proxies", action="store_true")
    p.add_argument("--side", type=int, default=1152)
    p.add_argument("--beats")
    p.add_argument("--frames")
    p.add_argument("--instant", action="store_true", help="Use the center sample only")
    p.add_argument("--workers", type=int, default=1)
    return p.parse_args()


def main():
    opts = cli()
    frames = range(FRAMES)
    if opts.beats:
        frames = [frame_no(float(b)) for b in opts.beats.split(",")]
    if opts.frames:
        frames = range(*[int(x) for x in opts.frames.split(":")])
    compose(
        opts.job,
        opts.out,
        opts.tall,
        opts.side,
        opts.take or opts.job / "plates",
        dict.fromkeys(frames),
        opts.workers,
        opts.proxies,
        opts.instant,
    )


if __name__ == "__main__":
    main()
