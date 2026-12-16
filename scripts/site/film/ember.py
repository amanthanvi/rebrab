"""Ember, the studio display artwork. Linear-light folds with a narrow, tinted rim.
Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import argparse
from pathlib import Path

import numpy as np
from PIL import Image


def plate(x, y):
    # The field covers the upper right of the screen. Shape the paths before
    # computing the highlights so the grain follows each individual fold.
    x = (x + 0.05) * 1.14
    y = (y - 0.07) * 1.1
    u = x - 0.108 * np.sin(4.1 * y + 0.7) + 0.032 * np.cos(y * 7.35 + 2.7 * x - 1.92)
    v = y + 0.035 * np.sin(5.78 * x + 7.52 * y - 1.52)
    u += 0.052 * np.sin(5.2 * v + 5.45 * u + 0.3)
    v += 0.127 * np.sin(5.3 * u + 0.7 * v - 0.6)
    v *= 1.04
    v += 0.068 * np.sin(5.21 * u + 5.55 * v + 0.4) - 0.075 * np.sin(5.3 * u + 2.4 * v - 3.3)
    u += 0.086 * np.cos(6.5 * v - 2 * u + 0.8)
    u += 0.071 * np.cos(5.7 * v - 2.81 * u - 1.94)
    v += 0.095 * np.cos(5.92 * u + 1.92 * v + 0.78)

    def bell(z):
        return np.exp(-np.square(z))

    def c(r, g, b):
        return np.array((r, g, b), np.float32)

    def show(f):
        return f[..., None]

    def ramp(z):
        t = np.clip(z, 0, 1)
        return t * t * (3 - 2 * t)

    # Broad distant light.
    light = 1.85 * bell((u - 1.12) / 0.27) * bell((v + 0.08) / 0.39) + 0.047 * bell((u - 0.24) / 0.29) * bell(
        (v - 0.35) / 0.19
    )
    light += 0.065 * bell((u - 0.48) / 0.27) * bell((v - 0.42) / 0.51)
    field = c(0.0018, 0.002, 0.003) + show(light) * c(0.48, 0.012, 0.0008)
    # A sequence of rising surfaces. The highlight can trail in a different
    # direction from the contour. The two short front folds keep their cores dark.
    for j in range(6):
        if j == 0:
            d = v - (0.478 - 0.19 * u + 0.25 * np.cos(4.8 * u - 0.93))
            a = 0.84 * bell((u - 0.895) / 0.32) + 0.063
            tight = 1.4
            angle = 1.76
        elif j == 1:
            d = v - (0.184 + 0.52 * u - 0.24 * np.cos(4.6 * u - 4.4))
            a = 2.83 * bell((u - 0.011) / 0.19) + 0.036
            tight = 1.17
            angle = 1.33
        elif j == 2:
            d = v - (0.678 - 0.43 * u + 0.261 * np.sin(4.2 * u - 1.75))
            a = (
                0.031
                + 4.155 * bell((u - 0.941) / 0.20)
                + 0.27 * bell((u - 0.697) / 0.084)
                + 2.12 * bell((u - 0.18) / 0.23)
            )
            tight = 0.975
            angle = 1
        elif j == 3:
            d = v - (0.923 - 0.87 * u + 0.235 * np.sin(5.38 * u - 1.15))
            a = (
                0.056
                + 2.69 * bell((u - 1.128) / 0.13)
                + 0.65 * bell((u - 0.93) / 0.125)
                + 2.66 * bell((u - 0.611) / 0.24)
            )
            tight = 0.91
            angle = 1.14
        elif j == 4:
            d = v - (1.092 - 0.734 * u + 0.249 * np.sin(6.11 * u - 0.86))
            a = 0.046 + 3.8 * bell((u - 0.725) / 0.26) + 1.6 * bell((u - 0.055) / 0.22)
            tight = 0.88
            angle = 1.46
        else:
            d = v - (1.298 - 0.354 * u + 0.183 * np.cos(7.09 * u - 0.93))
            a = 0.64 + 0.27 * bell((u - 1.12) / 0.23)
            tight = 1.2
            angle = 0.83
        q = d / (tight * (0.91 + 0.15 * np.sin(6.21 * u + 1.46 * j)))
        tint = 0.47 + 0.36 * np.sin(6.44 * u + 2.43 * j) + 0.1 * np.sin(15 * u + 2.11 * j)
        # Width-dependent self shadow and copper reflected light.
        field *= show(1 - 0.81 * bell((q + 0.085) / 0.128))
        field += show(a * bell((q + 0.032) / 0.088) * 0.073) * c(1, 0.067, 0.002)
        field += show(a * bell(q / 0.027) * 0.116) * c(1, 0.133, 0.017)
        face = c(0.001, 0.0011, 0.0016) + show(0.99 * a * bell((q + 0.042) / 0.059)) * c(1, 0.020, 0.0007)
        face += show(a * (0.033 + 0.135 * tint) * bell((q - 0.035) / 0.147)) * c(0.915, 0.021, 0.004)
        face += show(a * (0.007 + 0.143 * tint) * bell((q - 0.128) / 0.21)) * c(0.412, 0.062, 0.038)
        # Rolling highlights fall off much more rapidly than the body colour.
        edge = (0.94 + 0.25 * np.cos(4.85 * u - angle * j)) * a
        face += show(0.77 * edge * bell((q + 0.003) / 0.033)) * c(1, 0.125, 0.004)
        face += show(0.64 * np.square(edge) * bell((q + 0.003) / 0.012)) * c(1, 0.315, 0.034)
        face += show(0.54 * np.square(edge) * bell((q - 0.0001) / 0.003)) * c(1, 0.612, 0.323)
        y1 = q / (1.26 + 0.43 * np.cos(7 * u + 1.1))
        ref = bell((y1 - 0.072) / 0.069)
        lines = np.cos(174 * y1 - 3 * u + 1.2 * np.sin(55 * y1) + j) ** 2 + 0.32 * np.sin(123 * y1 + u - j)
        face += show(a * 0.22 * ref * lines * (0.22 + 0.52 * tint)) * c(0.96, 0.052, 0.014)
        face += show(0.56 * a * bell((y1 - 0.00084) / 0.0013)) * c(1, 0.78, 0.69)
        bridge = ramp((q + 0.00046) / 0.00092)
        field = field * (1 - show(bridge)) + face * show(bridge)
    # Gently roll off peak red into gold, leaving the darks almost neutral.
    field += show(0.012 * bell((x - 0.51) / 0.10) * bell((y - 0.26) / 0.23)) * c(0.4, 0.255, 0.13)
    field *= show(0.94 - 0.36 * bell((x + 0.04) / 0.34))
    c1 = np.clip(field, 0, 30)
    return np.minimum(1, np.power(c1 / (0.865 + c1), 1 / 1.90) * 1.085)


def make(width, dest):
    height = round(width * 0.6875)
    out = np.empty((height, width, 3), np.uint8)
    x = np.linspace(0, 1, width, dtype=np.float32)[None, :]
    rng = np.random.default_rng(1277)
    for y0 in range(0, height, 96):
        y = np.arange(y0, min(height, y0 + 96), dtype=np.float32)[:, None] / height
        val = plate(x, y) * 255
        val += rng.normal(size=val.shape[:2])[..., None] * 0.64
        out[y0 : y0 + 96] = np.rint(val).clip(0, 255).astype("uint8")
    Image.fromarray(out).save(dest, compress_level=3)


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("dest", type=Path)
    p.add_argument("--width", type=int, default=5120)
    a = p.parse_args()
    make(a.width, a.dest)
