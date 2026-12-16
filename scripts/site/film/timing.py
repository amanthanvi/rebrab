"""Music time and the projection shared by the physical and graphic parts of the film.
Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

from bisect import bisect_right
from functools import lru_cache
from math import exp, log
from pathlib import Path

SITE = Path(__file__).resolve().parents[3] / "site"
RATE = 48_000
STEP = 23_340
LEAD = 9_600
FPS = 60
FRAMES = 1413
SAMPLES = FRAMES * RATE // FPS
PITCH = 1.77
HIDDEN = ("vpn", "timer", "cup", "notes", "chart", "key", "headphones", "cloud")
SYSTEM = ("moon", "batt", "wifi", "search", "controls")
ROW = HIDDEN + ("frame",) + SYSTEM
SIZE = {
    "vpn": 1.03,
    "timer": 1.12,
    "cup": 1.20,
    "notes": 1.07,
    "chart": 1.11,
    "key": 1.23,
    "headphones": 1.14,
    "cloud": 1.32,
    "frame": 1.22,
    "moon": 1.06,
    "batt": 1.40,
    "wifi": 1.25,
    "search": 1.04,
    "controls": 1.12,
}
RIGHT = 8.47


def music(frame):
    return ((frame + 0.5) * (RATE / FPS) - LEAD) / STEP


def frame_no(beat):
    return max(0, min(FRAMES - 1, int((LEAD + beat * STEP) * FPS / RATE)))


def clamp(t):
    return min(1, max(0, t))


def mix(a, b, t):
    return a + (b - a) * t


def eased(t, a, b):
    x = clamp((t - a) / (b - a))
    return x * x * (3 - 2 * x)


def s(t, a, b):
    x = clamp((t - a) / (b - a))
    return x**3 * (x * (6 * x - 15) + 10)


def coast(t, a, b):
    x = clamp((t - a) / (b - a))
    return 1 - (1 - x) ** 4


def pulse(t, center, width):
    return exp(-(((t - center) / width) ** 2))


@lru_cache(maxsize=512)
def knots(poses):
    xs, ys = zip(*poses)
    n = len(xs) - 1
    h = [xs[i + 1] - xs[i] for i in range(n)]
    v = [(ys[i + 1] - ys[i]) / h[i] for i in range(n)]
    m = [0.0]
    for j in range(1, n):
        a, b = v[j - 1], v[j]
        if a * b <= 0:
            m.append(0.0)
        else:
            c, d = 2 * h[j] + h[j - 1], h[j] + 2 * h[j - 1]
            m.append((c + d) / (c / a + d / b))
    return xs, ys, m + [0.0]


def track(t, *poses):
    """Shape-preserving Hermite interpolation. Ease only at true reversals."""
    xs, ys, m = knots(poses)
    if t <= xs[0]:
        return ys[0]
    if t >= xs[-1]:
        return ys[-1]
    j = bisect_right(xs, t) - 1
    dt = xs[j + 1] - xs[j]
    x = (t - xs[j]) / dt
    a = ys[j]
    b = ys[j + 1]
    return mix(a, b, x * x * (3 - 2 * x)) + dt * x * (x - 1) * ((x - 1) * m[j] + x * m[j + 1])


def dolly(t, *poses):
    return exp(track(t, *tuple((p, log(x)) for p, x in poses)))


def dims(tall):
    return (1080, 1920) if tall else (1920, 1080)


def open_view(b, tall):
    """The status icon's center and the projected space between adjacent icons."""
    w, h = dims(tall)
    # Ease through the second kick, then brake as the bar comes into focus.
    scale = dolly(
        b,
        (2.07, 1305 if tall else 1284),
        (2.48, 1180 if tall else 1150),
        (3.08, 565 if tall else 691),
        (3.66, 204 if tall else 242),
        (4.32, 111 if tall else 124),
        (5.09, 98 if tall else 105.5),
        (6.06, 101 if tall else 107.5),
        (7.81, 92 if tall else 101),
        (9.52, 96 if tall else 104),
    )
    x = w * (0.5 + (0.211 if tall else -0.017) * s(b, 3.3, 5.08))
    y = h * (0.5 - (0.206 if tall else 0.257) * s(b, 3.14, 5.04))
    return x, y, scale


def return_view(b, tall):
    """Land on the newly revealed cloud, one place left of Rebrab."""
    w, h = dims(tall)
    pitch = dolly(
        b,
        (27.1, 154 if tall else 162),
        (28.68, 125 if tall else 143),
        (29.51, 126 if tall else 146),
        (30.2, 135 if tall else 154),
        (31.39, 208 if tall else 247),
        (32.07, 381 if tall else 481),
        (33.28, 943 if tall else 1250),
        (33.68, 1011 if tall else 1330),
    )
    flight = s(b, 29.94, 32.8)
    cx = mix(w * (0.75 if tall else 0.573), w * 0.5 + pitch, flight)
    cy = h * track(
        b,
        (27.1, -0.39),
        (27.65, -0.232),
        (28.53, 0.277 if tall else 0.264),
        (29.28, 0.305 if tall else 0.28),
        (30.52, 0.341 if tall else 0.308),
        (32.87, 0.5),
    )
    return cx, cy, pitch


WORK = HIDDEN[-5:]

# Measured from the first attack, with a short pre-roll for the opening pan.
DOWN = (16.0, 17.0)
UP = (18.057, 17.77)
RAILS = (38.25, 38.50, 38.75)


def key_span(b, tall):
    width = dolly(
        b,
        (14.25, 10.75),
        (14.65, 6.6),
        (15, 3.925),
        (15.27, 3.865),
        (15.71, 4.94),
        (16.173, 4.977),
        (16.53, 5.275),
        (16.76, 4.981),
        (17.225, 4.905),
        (17.64, 4.005),
        (17.971, 2.855),
        (18.265, 1.20),
        (18.74, 0.232),
        (19.32, 0.211),
    )
    if tall:
        width *= track(
            b,
            (14.51, 0.665),
            (15, 0.711),
            (15.78, 0.531),
            (16.194, 0.537),
            (16.465, 0.719),
            (16.786, 0.548),
            (17.426, 0.526),
            (18.18, 0.64),
            (18.83, 0.718),
        )
    return width


BADGE = 1.565
CAMERA_STOP = 42.53
STILL_PLATE = frame_no(CAMERA_STOP) + 1
END_PLATE = frame_no(44.91)
PLATES = {
    "opening": range(frame_no(4.55) + 1),
    "keys": range(frame_no(14.4), frame_no(19) + 1),
    # The compositor uses two lighting passes after the camera stops.
    "finale": (*range(frame_no(31.08), STILL_PLATE + 1), END_PLATE),
}


def lockup(b, tall):
    w, h = dims(tall)
    # The framing here is also used by the physical camera once the
    # icon has turned face up. The type can uncover from behind its edge.
    a = s(b, 40.395, 42.116)
    if tall:
        size = dolly(b, (39.89, 760), (40.38, 648), (41.81, 394), (CAMERA_STOP, 374))
        return w * 0.5, mix(h * 0.5, 640, a), size
    size = dolly(b, (39.89, 754), (40.38, 576), (41.81, 270), (CAMERA_STOP, 257))
    return mix(w * 0.5, 520, a), mix(h * 0.5, 482, a), size
