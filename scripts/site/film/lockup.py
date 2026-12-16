"""The physical app icon and final wordmark.
Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import skia
from graphics import radial, typeset
from timing import END_PLATE, STILL_PLATE, coast, lockup, music, pulse, s


def badge(a, n, x, y, width):
    if n <= STILL_PLATE or n >= END_PLATE:
        a.overlay("finale", min(n, END_PLATE))
        return
    # Once the camera is still, only the softboxes move. Blend their two
    # exposures to keep the narrow nickel rims from flashing on the last chord.
    first = a.plate("finale", STILL_PLATE)
    last = a.plate("finale", END_PLATE)
    scale = skia.Matrix.Scale(a.w / first.width(), a.h / first.height())
    t = (n - STILL_PLATE) / (END_PLATE - STILL_PLATE)
    light = skia.Shaders.Lerp(t, first.makeShader(localMatrix=scale), last.makeShader(localMatrix=scale))
    side = width + 24
    a.shade(light, x - side / 2, y - side / 2, side, side)


def ending(a, b, n):
    b = min(b, music(END_PLATE))
    x, y, width = lockup(b, a.tall)
    heat = 0.24 * pulse(b, 34.8, 1.53) + 0.69 * pulse(b, 36.68, 1.36) + 0.48 * pulse(b, 38.13, 0.86)
    a.studio(heat, 0.5 + 0.23 * pulse(b, 36.69, 1.9))
    if b > 39:
        glow = s(b, 39, 40.5) * (0.194 + 0.049 * pulse(b, 44, 0.43))
        a.shade(
            radial(x, y, width * 1.551, (0, "8092b2", glow), (0.5, "50596e", glow * 0.36), (1, "433b40", 0))
        )
    if b >= 40.51:
        # Move the whole name on one baseline. Additional tracking
        # contracts with the last notes. No two letters cross in motion.
        w, h = a.w, a.h
        size = 236 if a.tall else 252
        tracking = -0.059
        wt = 650
        title = "Rebrab"
        tw = typeset(title, size, wt, tracking)[1]
        left = (w - tw) / 2 if a.tall else 706
        ty = 1006 if a.tall else 482
        if a.tall:
            top = y + 0.533 * width
            a.clip(0, top, w, h - top)
        else:
            cut = x + 0.54 * width
            a.clip(cut, 0, w - cut, h)
        total = 0
        spread = 17 * (1 - s(b, 40.838, 42.035))
        for j, c in enumerate(title):
            delay = 0.087 * j
            reveal = coast(b, 40.871 + delay, 42.157 + delay)
            if a.tall:
                px = left + total + (j - 2.5) * spread * 0.286
                py = y + width * 0.5 + 179 + 51 * (1 - reveal)
            else:
                px = x + width * 0.5 + 57.5 + total + (j - 5) * spread
                py = ty + 71 * (1 - reveal)
            opacity = s(b, 40.881 + delay, 41.641 + delay)
            a.text(c, px, py, size, wt, tracking, "fafafb", opacity, 0)
            total += typeset(c, size, wt, tracking)[1] + tracking * size
        a.pop()
        alpha = s(b, 43.446, 44.272)
        ty = 1223 if a.tall else 711
        if alpha > 0:
            a.text(
                "Free and open source for Mac.",
                w * 0.5,
                ty + 38 * (1 - coast(b, 43.584, 44.55)),
                59 if a.tall else 64,
                481,
                -0.032,
                "c6c7cb",
                alpha,
            )
    badge(a, n, x, y, width)
    a.lens(0.476)
