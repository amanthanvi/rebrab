#!/usr/bin/env python3
"""Draw the original woodland wallpaper in the interactive menu bar example.

Optional artwork build only. Requires numpy and Pillow. Run from the repository root.
Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

from pathlib import Path
import random

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

W, H = 2640, 760
rng = random.Random(1963)
randoms = np.random.default_rng(155)
x = np.arange(W) / W
y = np.arange(H)[:, None] / H


def rgb(color):
    return np.array(list(bytes.fromhex(color)), dtype=float)


def waves(knots, amplitude):
    return np.interp(x, np.linspace(0, 1, knots), randoms.normal(size=knots)) * amplitude


def ridge(heights, roughness):
    # A distinct hand-set profile for each ridge, with smaller outcrops at several scales.
    base = np.interp(x, *zip(*heights))
    return base + sum(waves(n, a * roughness) for n, a in [(27, .025), (60, .014), (150, .009), (390, .004), (1100, .002)])


def sky():
    colors = [rgb(c) for c in ["7faac2", "e6bab0", "ffca9c", "ffe4b5", "f5e4c9"]]
    bands = [0, .28, .48, .68, 1.0]
    heights = np.maximum(0, y - (x - .28) ** 2 * .51)
    pixels = np.stack([np.interp(heights, bands, channel) for channel in zip(*colors)], axis=-1)
    radius = np.hypot((x - .289) * W, (y - .385) * H)
    light = np.exp(-radius / 385)[:, :, None]
    pixels = pixels * (1 - .84 * light) + rgb("ffdb9e") * light * .84
    pixels += (np.exp(-radius / 113) * 37)[:, :, None]
    # Low rolling streaks of light.
    for _ in range(26):
        center = rng.uniform(.08, .57)
        path = center + waves(6, .019) + waves(18, .0025)
        thickness = np.clip(.007 + waves(12, .007), .002, .027)
        glow = np.exp(-((y - path) / thickness) ** 2)
        pixels += glow[:, :, None] * rng.uniform(1.5, 7)
    pixels[radius <= 52] = rgb("fffae6")
    return pixels


def pine(draw, cx, bottom, height):
    top = bottom - height
    px = lambda ratio: int(cx + height * ratio)
    width = rng.uniform(.078, .172)
    # Tapering trunk. The boughs fall at a slightly different angle on each side.
    draw.polygon([(cx, top), (px(-.016), bottom), (px(.016), bottom)], fill=255)
    for side in (-1, 1):
        h = .04
        while h < .95:
            start = top + h * height
            span = width * h ** .72 * side * rng.uniform(.55, 1.08)
            end = start + abs(span) * height * rng.uniform(.53, 1.47)
            draw.polygon([(cx, int(start)), (px(span), int(end)), (px(.4 * span), int(end + .013 * height)),
                          (px(.52 * span), int(end + .038 * height)), (cx, int(start + height * .09))], fill=255)
            h += rng.uniform(.018, .052)


def paint(pixels, heights, color, mist, roughness, trees=0, softness=0):
    profile = ridge(heights, roughness)
    line = list(zip(range(W), map(int, H * profile)))
    layer = Image.new("L", (W, H))
    draw = ImageDraw.Draw(layer)
    draw.polygon([(0, H), *line, (W, H)], fill=255)
    if trees:
        for _ in range(int(39000 / trees)):
            col = rng.randrange(W)
            if profile[col] < 1.45:
                h = rng.uniform(.1, 1.1) * trees * (.68 + .32 * np.cos(31 * x[col]))
                pine(draw, col, line[col][1] + int(h * .15), h)
    if softness:
        layer = layer.filter(ImageFilter.GaussianBlur(softness))
    alpha = np.asarray(layer, dtype=float)[:, :, None] / 255
    smooth = np.convolve(np.pad(profile, 100, mode="edge"), np.ones(201) / 201, mode="valid")
    distance = np.maximum(0, y - smooth)
    fog = np.clip(distance * 2.2 + np.exp(-abs(x - .289) * 6) * .4, 0, 1)[:, :, None]
    ink = rgb(color) * (1 - fog) + rgb(mist) * fog
    pixels *= 1 - alpha
    pixels += ink * alpha


def main():
    art = sky()
    paint(art, [(0, .45), (.12, .37), (.31, .55), (.42, .43), (.51, .48), (.72, .28), (.81, .43), (.93, .23), (1, .3)],
          "a98487", "ffd8ac", 1.15, softness=1.1)
    paint(art, [(0, .26), (.16, .51), (.27, .65), (.37, .59), (.50, .53), (.69, .42), (.79, .5), (1, .26)],
          "746b7d", "ffc8a3", .86, softness=.8)
    paint(art, [(0, .37), (.09, .44), (.27, .61), (.50, .75), (.73, .56), (.86, .42), (1, .38)],
          "4c5f72", "efb39a", .74, 10, .7)
    paint(art, [(0, .43), (.16, .71), (.26, .85), (.45, .73), (.61, .63), (.7, .50), (.78, .53), (.92, .30), (1, .28)],
          "304d5b", "bd9692", .64, 24, .5)
    paint(art, [(0, .49), (.14, .67), (.33, .83), (.58, .91), (.78, .73), (.87, .61), (1, .49)],
          "193d47", "7a777c", .7, 47, .25)
    paint(art, [(0, .68), (.17, .87), (.3, 1.01), (.48, 1.14), (.66, .85), (.89, .57), (1, .44)],
          "133039", "30545c", .71, 94)
    paint(art, [(0, .71), (.13, 1.05), (.24, 1.19), (.38, 1.34), (.70, 1.2), (.88, .91), (1, .78)],
          "0a242d", "193440", .78, 195)
    art += randoms.normal(0, 1.65, size=(H, W, 1))
    output = Path(__file__).resolve().parents[2] / "site" / "valley.webp"
    Image.fromarray(np.uint8(art.clip(0, 255))).save(output, quality=86, method=6)


if __name__ == "__main__":
    main()
