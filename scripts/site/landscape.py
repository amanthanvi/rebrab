#!/usr/bin/env python3
"""Draw the coast used by Rebrab's demo and film. Requires NumPy and Pillow.
Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

from argparse import ArgumentParser
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[2]
W, H = 3200, 1800
rng = np.random.default_rng(4763)
x = np.linspace(0, 1, W, dtype=np.float32)
y = np.linspace(0, 1, H, dtype=np.float32)[:, None]


def rgb(code):
    return np.array(tuple(bytes.fromhex(code)), dtype=np.float32)


def mix(a, b, t):
    return a + (b - a) * np.clip(t, 0, 1)[..., None]


def blend(a, b, c, amount):
    return mix(mix(a, b, amount * 2), c, amount * 2 - 1)


def profile(knots, jagged=1):
    u, v = zip(*knots)
    line = np.interp(x, u, v)
    for scale in (39, 91, 163, 474, 800, 1860):
        variation = np.interp(x, np.linspace(0, 1, scale), rng.standard_normal(scale))
        line += jagged * variation * 0.056 / scale**0.63
    return line


def main():
    cli = ArgumentParser(description=__doc__)
    cli.add_argument("--master", type=Path, help="Optional 16:9 production master, outside site/")
    args = cli.parse_args()
    sx, sy = 0.34, 0.476
    horizon = 0.594
    dist = np.hypot((x - sx) * W / H, y - sy)
    sky = blend(rgb("213f91"), rgb("779edb"), rgb("ffd9ab"), y / 0.574)
    sky = mix(sky, rgb("f98c72"), np.exp(-(((x - sx) / 0.46) ** 2 + ((y - 0.51) / 0.102) ** 2)) * 0.92)
    sky = mix(sky, rgb("ffbe76"), np.exp(-((dist / 0.229) ** 2)) * 0.94)
    sky = mix(sky, rgb("fff3be"), np.exp(-((dist / 0.097) ** 2)))
    sky = mix(sky, rgb("fffbe3"), (0.066 - dist) * H)
    # Thin parallel strokes in a warm bank of clouds.
    for _ in range(50):
        cx = rng.uniform(-0.08, 1.05)
        cy = rng.uniform(0.354, 0.545)
        width = rng.uniform(0.004, 0.113)
        height = rng.uniform(0.00020, 0.0020)
        if abs(cx - sx) < 0.1:
            continue
        row = int(cy * H)
        band = slice(row - 12, row + 12)
        weight = 1 - ((x - cx) / width) ** 2 - ((y[band] - cy + 0.006 * (x - cx)) / height) ** 2
        sky[band] = mix(sky[band], rgb("fff3dd"), np.maximum(0, weight) * rng.uniform(0.12, 0.42))
    sea = blend(rgb("bcabc0"), rgb("4474b0"), rgb("192d63"), (y - horizon) / 0.33)
    sea = mix(sea, rgb("fb9871"), np.exp(-(((x - sx) / 0.215) ** 2)) * np.exp(-np.maximum(y - horizon, 0) * 5))
    water = y >= horizon
    artwork = np.where(water[..., None], sea, sky)
    # Break the reflection into individual slivers.
    for _ in range(8800):
        row = rng.integers(round(horizon * H), H)
        low = (row / H - horizon) / (1 - horizon)
        length = rng.uniform(0.0003, 0.006 + low * 0.019)
        glow = rng.random() < 0.54
        mid = rng.normal(sx, 0.015 + low * 0.042) if glow else rng.uniform()
        if not 0 < mid < 1:
            continue
        stretch = slice(max(0, int((mid - length) * W)), min(W, int((mid + length) * W)))
        strip = artwork[row : row + 1 + int(low * 3), stretch, :]
        strength = (0.3 + 0.6 * rng.random()) if glow else (0.025 + 0.14 * rng.random())
        if glow:
            tone = rgb("fff7c7") if rng.random() < 0.58 else rgb("ffce78")
        else:
            tone = rgb("e3dcf9") if rng.random() < 0.48 else rgb("1f3b73")
        strip[:] = strip * (1 - strength) + tone * strength

    def cape(knots, base, top, bottom, texture=1, lit=False):
        edge = profile(knots, texture)
        lower = profile(base, 0.19)
        face = y - edge
        land = mix(rgb(top), rgb(bottom), (y - edge) / (0.09 + (lower - edge) * 0.8))
        if lit:
            # Broken rim light, strongest on the western faces.
            slope = np.gradient(np.convolve(edge, np.ones(22) / 22, "same")) * -W
            strength = np.clip(slope * 0.15, 0.012, 0.27) * np.exp(-np.maximum(face, 0) * 102)
            land = mix(land, rgb("f9a46b"), strength)
        opacity = np.clip(face * H, 0, 1) * np.clip((lower - y) * H, 0, 1)
        artwork[:] = mix(artwork, land, opacity)

    cape(
        [
            (0, 0.41),
            (0.113, 0.446),
            (0.135, 0.462),
            (0.174, 0.455),
            (0.253, 0.509),
            (0.267, 0.534),
            (0.34, 0.571),
            (0.4, 0.584),
            (0.49, 0.54),
            (0.539, 0.549),
            (0.68, 0.479),
            (0.749, 0.405),
            (0.77, 0.41),
            (0.92, 0.31),
            (1, 0.3),
        ],
        [(0, 0.595), (1, 0.595)],
        "9485ae",
        "f5b092",
        0.65,
    )
    cape(
        [
            (0, 0.413),
            (0.08, 0.44),
            (0.12, 0.459),
            (0.19, 0.492),
            (0.216, 0.53),
            (0.24, 0.539),
            (0.26, 0.567),
            (0.29, 0.578),
            (0.31, 0.6),
            (0.36, 0.62),
        ],
        [(0, 0.63), (0.134, 0.62), (0.219, 0.603), (0.328, 0.594)],
        "555d98",
        "c68b97",
    )
    cape(
        [
            (0.346, 0.628),
            (0.38, 0.588),
            (0.43, 0.561),
            (0.452, 0.535),
            (0.48, 0.539),
            (0.505, 0.512),
            (0.565, 0.494),
            (0.62, 0.463),
            (0.643, 0.452),
            (0.7, 0.402),
            (0.748, 0.39),
            (0.769, 0.377),
            (0.814, 0.403),
            (0.852, 0.36),
            (1, 0.355),
        ],
        [(0.34, 0.592), (0.49, 0.601), (0.62, 0.601), (0.69, 0.635), (1, 0.63)],
        "515d93",
        "c18592",
        0.93,
    )
    cape(
        [
            (0.385, 0.66),
            (0.404, 0.606),
            (0.474, 0.574),
            (0.52, 0.566),
            (0.54, 0.545),
            (0.592, 0.52),
            (0.615, 0.499),
            (0.686, 0.46),
            (0.73, 0.478),
            (0.782, 0.444),
            (0.795, 0.42),
            (0.826, 0.43),
            (0.91, 0.36),
            (1, 0.27),
        ],
        [(0.374, 0.6), (0.55, 0.616), (0.68, 0.62), (0.76, 0.657), (1, 0.7)],
        "414e91",
        "736795",
        1,
        True,
    )
    cape(
        [
            (0, 0.428),
            (0.058, 0.447),
            (0.105, 0.489),
            (0.13, 0.553),
            (0.162, 0.564),
            (0.207, 0.604),
            (0.21, 0.615),
            (0.25, 0.626),
            (0.26, 0.74),
        ],
        [(0, 0.719), (0.12, 0.664), (0.15, 0.638), (0.264, 0.624)],
        "253464",
        "555989",
        1.23,
    )
    cape(
        [
            (0.46, 0.717),
            (0.503, 0.621),
            (0.524, 0.61),
            (0.54, 0.571),
            (0.596, 0.554),
            (0.602, 0.534),
            (0.62, 0.533),
            (0.645, 0.511),
            (0.696, 0.499),
            (0.724, 0.459),
            (0.76, 0.446),
            (0.815, 0.426),
            (0.831, 0.408),
            (0.86, 0.398),
            (0.898, 0.364),
            (0.931, 0.379),
            (1, 0.294),
        ],
        [(0.45, 0.63), (0.572, 0.634), (0.63, 0.649), (0.72, 0.659), (0.842, 0.703), (1, 0.76)],
        "212e62",
        "334778",
        1.12,
        True,
    )
    # Low rocks interrupt the waterline.
    for _ in range(28):
        center = rng.choice([rng.uniform(0.153, 0.253), rng.uniform(0.421, 0.564)])
        ypos = rng.uniform(0.668, 0.716)
        radius = rng.uniform(0.0012, 0.006)
        line = np.maximum(0, 1 - np.abs((x - center) / radius))
        height = (
            radius
            * rng.uniform(0.28, 0.85)
            * np.sqrt(line)
            * (1 + 0.18 * np.sin(1200 * x) + 0.12 * np.cos(3107 * x))
        )
        segment = slice(int((ypos - radius * 1.6) * H), int(ypos * H))
        patch = artwork[segment]
        patch[:] = mix(patch, rgb("363d61"), (y[segment] - ypos + height) * H)
    cape(
        [
            (0.42, 0.989),
            (0.45, 0.845),
            (0.536, 0.751),
            (0.59, 0.72),
            (0.634, 0.663),
            (0.685, 0.63),
            (0.71, 0.561),
            (0.744, 0.553),
            (0.774, 0.502),
            (0.793, 0.498),
            (0.818, 0.466),
            (0.883, 0.446),
            (0.92, 0.416),
            (0.946, 0.382),
            (1, 0.34),
        ],
        [(0.36, 1.2), (1, 1.2)],
        "14234e",
        "080f29",
        1.48,
        True,
    )
    cape(
        [
            (0, 0.545),
            (0.03, 0.577),
            (0.075, 0.615),
            (0.098, 0.673),
            (0.153, 0.709),
            (0.193, 0.774),
            (0.237, 0.838),
            (0.302, 1.1),
        ],
        [(0, 1.1), (1, 1.1)],
        "14244b",
        "09152e",
        1.35,
    )
    cape(
        [
            (0.423, 1.1),
            (0.51, 0.842),
            (0.626, 0.749),
            (0.654, 0.704),
            (0.712, 0.665),
            (0.77, 0.642),
            (0.784, 0.589),
            (0.832, 0.548),
            (0.879, 0.48),
            (0.909, 0.489),
            (0.952, 0.45),
            (1, 0.391),
        ],
        [(0, 1.1), (1, 1.1)],
        "0e1a39",
        "060f25",
        1.64,
    )
    artwork += rng.normal(0, 1.68, size=(H, W, 1))
    image = Image.fromarray(np.clip(artwork, 0, 255).astype("uint8"))
    pen = ImageDraw.Draw(image)
    for cx, cy, width in [
        (0.221, 0.414, 13),
        (0.198, 0.401, 8),
        (0.241, 0.389, 9),
        (0.255, 0.41, 7),
        (0.186, 0.427, 6),
    ]:
        i, j = round(cx * W), round(cy * H)
        pen.line(
            [(i - width, j - 2), (i - 4, j - 1), (i, j + 2), (i + 4, j - 2), (i + width, j - 5)],
            fill="#293454",
            width=2,
        )
    if args.master:
        image.save(args.master)
    # The site uses a shallower crop. Keep the whole scene in the film.
    image.crop((0, 392, W, 1472)).resize((2560, 864), Image.Resampling.LANCZOS).save(
        ROOT / "site/coast.webp", quality=90, method=6
    )


if __name__ == "__main__":
    main()
