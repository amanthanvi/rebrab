"""Mac display, menu bar and the first part of the demonstration.
Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import math

import skia
from graphics import WHITE, linear, tint, typeset
from timing import (
    HIDDEN,
    PITCH,
    RIGHT,
    SIZE,
    SYSTEM,
    clamp,
    coast,
    dolly,
    eased,
    key_span,
    mix,
    open_view,
    pulse,
    s,
    track,
)


def perspective(a, x, y, q, b):
    a.push(x, y, q / 100)
    # A subtle orbit, rotating around the button's fixed anchor point.
    hand = s(b, 4.35, 5.8) * (1 - s(b, 12.9, 14.32))
    tilt = track(
        b, (4.18, 0), (5.73, -0.028), (7.05, -0.017), (9.26, 0.003), (11.78, 0.014), (13.19, -0.021), (14.42, 0)
    )
    a.c.concat(skia.Matrix.MakeAll(1, -0.016 * hand, 0, tilt, 1, 0, -0.000033 * hand, 0.00001 * hand, 1))


def artwork(a, b):
    if not a.tall:
        return (-1384 + 30 * s(b, 6.08, 9.8), -70, 2250, 1546.875)
    return (-1698, -72, 2800, 1925) if b > 22 else (-1338, -72, 2440, 1677.5)


def environment(a, b, show):
    if show <= 0:
        return
    if show < 1:
        a.layer(show)
    x, y, w, h = artwork(a, b)
    right = RIGHT * 100
    width = 4000
    edge = right - width
    # A clamshell display. The shoulder, lip, black mask and lit pixel area
    # each have their own radius. Highlights move with the viewing angle.
    radius, top = 79, -59
    glint = mix(-270, 762, s(b, 3.16, 6.35)) - 650 * s(b, 9.87, 12.8)

    def border(extra, r, shader, stroke=0):
        a.shade(shader, edge - extra, top - extra, width + 2 * extra, 2850 + 2 * extra, r, stroke=stroke)

    border(
        38,
        radius + 38,
        linear(
            (-968, -85),
            (917, -93),
            (0, "494a53"),
            (0.18, "16161a"),
            (0.57, "9a999f"),
            (0.87, "212227"),
            (0.96, "a4a4a8"),
            (1, "25252b"),
        ),
    )
    border(
        36,
        radius + 36,
        linear(
            (glint - 930, -91),
            (glint + 860, -91),
            (0, "111216"),
            (0.3, "52535a"),
            (0.55, "e4e0dc"),
            (0.79, "1b1c20"),
            (1, "56555d"),
        ),
    )
    border(32, radius + 32, linear((0, -100), (0, -64), (0, "07070a"), (0.36, "121216"), (1, "09090b")))
    a.shade(
        linear(
            (glint - 410, -83), (glint + 410, -83), (0, "787c84", 0), (0.5, "c4c2c7", 0.29), (1, "d0d0d1", 0)
        ),
        edge - 29,
        top - 29,
        width + 58,
        2900,
        radius + 29,
        stroke=1.6,
    )
    a.clip(edge, top, width, 2800, radius)
    a.box(edge, top, width, 2850, 0, "140b0b")
    a.image(a.ember, x, y, w, h)
    # Give the glass bar a restrained amount of live background colour.
    a.clip(edge, top, width, -2 * top)
    a.image(a.frost, x, y, w, h)
    a.box(edge, top, width, -2 * top, 0, "110e16", 0.34)
    a.shade(
        linear((-1000, 0), (741, 0), (0, "d4deff", 0.125), (0.39, "fdf8f6", 0.047), (1, "080812", 0.18)),
        edge,
        top,
        width,
        -2 * top,
    )
    a.box(edge, -top - 1, width, 1, 0, "ffffff", 0.105)
    a.pop()
    a.shade(
        linear(
            (glint - 840, -170), (glint + 90, 436), (0, "d5d4e5", 0.084), (0.68, "cfccdc", 0), (1, "d1ccce", 0)
        ),
        edge,
        top,
        width,
        2570,
    )
    a.pop()
    if show < 1:
        a.pop()


def chrome(a, x, y, w, h, r, b, alpha=1, texture=None):
    if alpha <= 0 or h < 3 or w < 3:
        return
    if alpha < 1:
        a.layer(alpha)
    # Separate the cast shadow from the two light-catching edges.
    a.box(x + 1, y + 14, w, h, r, "080405", 0.49, blur=19)
    a.box(x + 1, y + 3, w, h, r, "0a0504", 0.34, blur=3.4)
    a.clip(x, y, w, h, r)
    if texture:
        a.image(a.frost, *texture)
    a.box(x, y, w, h, 0, "201e24", 0.71)
    a.shade(
        linear(
            (x, y),
            (x + 0.026 * w, y + h),
            (0, "ffffff", 0.108),
            (0.24, "ffffff", 0.052),
            (0.73, "ded7d6", 0.018),
            (1, "e2dcda", 0.068),
        ),
        x,
        y,
        w,
        h,
    )
    a.pop()
    a.shade(
        linear(
            (x, y),
            (x + min(h * 0.86, w), y + h),
            (0, "fff9f5", 0.62),
            (0.28, "fff8ef", 0.37),
            (0.64, "fffaf5", 0.18),
            (1, "fffefe", 0.34),
        ),
        x,
        y,
        w,
        h,
        r,
        stroke=1.67,
    )
    a.box(x + 1.75, y + 1.75, w - 3.5, h - 3.5, r - 1.75, "000000", 0.14, stroke=1.25)
    if alpha < 1:
        a.pop()


def bar_items(a, b, arrive, active=1, retire=0):
    for j, key in enumerate(HIDDEN):
        dx = (j - 3.5) * 103
        delay = abs(dx) * 0.000852
        t = coast(b, arrive + 0.034 + delay, arrive + 0.519 + delay)
        out = eased(retire, 0.026 * j, 0.756 + 0.026 * j)
        if t <= 0 or out >= 1:
            continue
        settle = 1 + 0.072 * pulse(b, arrive + 0.333 + delay, 0.146)
        w0 = SIZE[key] * 100 / PITCH
        cx = dx * (0.86 + 0.14 * t) * (1 - 0.072 * out)
        cy = -24 * (1 - t) - 26 * (1 - active) - 83 * out
        a.icon(key, cx, cy, w0 * t * settle * (1 - 0.16 * out), WHITE, active * t * (1 - out))


def bar(a, b, x, y, arrive, texture, factor=1, depart=99):
    closing = s(b, depart, depart + 0.621)
    active = s(b, arrive - 0.093, arrive + 0.321) * (1 - s(b, depart + 0.092, depart + 0.528))
    if active <= 0:
        return
    a.push(x, y - 56 * factor * closing, factor)
    px, py, pw, ph = texture
    texture = ((px - x) / factor, (py - y) / factor + 56 * closing, pw / factor, ph / factor)
    f = s(b, arrive - 0.074, arrive + 0.578) * (1 - closing)
    w = (134 + 727 * f) * (1 + 0.014 * pulse(b, arrive + 0.574, 0.149))
    h = 83 + 51 * active
    y0 = -h / 2 - 33 * (1 - active)
    r = 43 * (0.75 + active * 0.25)
    chrome(a, -w / 2, y0, w, h, r, b, active, texture)
    a.clip(-w / 2, y0, w, h, r)
    bar_items(a, b, arrive, active, closing)
    a.pop()
    a.pop()


def status(a, b, intensity):
    # The perspective and projected outlines agree with the 3D plate.
    if intensity <= 0:
        return
    if intensity < 1:
        a.layer(intensity)
    click = pulse(b, 6.012, 0.121) + pulse(b, 12.015, 0.109)
    fill = s(b, 11.93, 12.09)
    hover = eased(b, 5.6, 5.86) * (1 - s(b, 6.28, 6.7)) + s(b, 11.49, 11.846) * (1 - s(b, 13.384, 14.091))
    a.box(-48, -49, 96, 98, 23, "ffffff", hover * 0.179 + click * 0.12)
    leave = s(b, 14.16, 14.798)
    for j, key in enumerate(SYSTEM):
        a.icon(key, (j + 1) * 100 + 46 * leave, 0, None, WHITE, 1 - leave)
    a.text("9:41 AM", 582, 0, 52, 570, -0.032, WHITE, s(b, 4.01, 4.31), 0)
    # The leading icon arrives last, preserving the left-to-right order.
    for index, key in enumerate(HIDDEN):
        lag = (len(HIDDEN) - 1 - index) * 0.123
        x = -(len(HIDDEN) - index) * 100
        # Keep the pile clear by starting distant icons early but letting
        # those nearest the status icon finish first.
        start = 6.022 + lag * 0.31
        f = s(b, start, 6.69 + lag * 1.37)
        if f >= 0.995:
            continue
        sz = SIZE[key] * 100 / PITCH
        near = eased(f, 0.36, 0.96)
        px = x * (1 - f)
        dist = eased(-px, 35, 102)
        a.icon(key, px, 0, sz * (0.55 + 0.45 * dist) * (1 - 0.23 * near), WHITE, dist)
    a.push(0, 0, 1 - click * 0.131)
    c = tint("ff5020", "ff4b12", s(b, 12, 14))
    a.icon("frame", 0, 0, None, c)
    if fill > 0:
        r = SIZE["frame"] * 50 / PITCH
        a.box(-r, -r, 2 * r, 2 * r, r * mix(0.58, 0.405, s(b, 14.09, 14.9)), c, fill)
    a.pop()
    if intensity < 1:
        a.pop()


def statement(a, b):
    if not 7.56 < b < 11.47:
        return
    portrait = a.tall
    size = 220 if portrait else 193
    weight = 610
    tracking = -0.052
    first = typeset("Make", size, weight, tracking)[1]
    second = typeset("room.", size, weight, tracking)[1]
    gutter = size * 0.232
    start = -(first + second + gutter) / 2
    base = 329 if portrait else 310
    for t, label, offset in ((8, "Make", 0), (9, "room.", first + gutter)):
        rise = coast(b, t - 0.196, t + 0.558)
        out = s(b, 10.32 + (t - 8) * 0.16, 11.15 + (t - 8) * 0.16)
        if rise <= 0 or out == 1:
            continue
        x = (-238 if portrait else -112 + 112 * s(b, 9.64, 10.96)) + (0 if portrait else start + offset)
        y = base + (size * 0.94 * (t - 8) if portrait else 0)
        a.clip(
            x - size * (1.75 if portrait else 0.27),
            y - size * 0.55,
            size * (3.5 if portrait else 3.042),
            size * 0.986,
        )
        y += size * 0.934 * ((1 - rise) - out)
        a.text(label, x, y, size, weight, tracking, WHITE, 1 - out, 0.5 if portrait else 0)
        a.pop()


def action_cam(a, b):
    x, y, p = open_view(b, a.tall)
    w, h = a.w, a.h
    if b > 9.52:
        x = track(
            b,
            (9.52, x),
            (11.75, w * 0.492),
            (12.53, w * 0.494),
            (13.46, w * (0.49 if not a.tall else 0.492)),
            (14.899, w * 0.5),
        )
        y = track(
            b,
            (9.52, y),
            (11.57, h * (0.322 if a.tall else 0.217)),
            (12.17, h * (0.329 if a.tall else 0.27)),
            (13.36, h * (0.365 if a.tall else 0.208)),
            (14.813, h * 0.5),
        )
        face = 1.86
        target = w * face * 100 / (SIZE["frame"] * 100 / PITCH)
        # The last part of the move uses precisely the keycap camera.
        key_width = key_span(b, a.tall)
        opening = dolly(
            b,
            (9.52, p),
            (10.418, 104 if a.tall else 111),
            (11.74, 139 if a.tall else 201),
            (12.32, 107 if a.tall else 173),
            (13.35, 108 if a.tall else 179),
            (13.918, 112 if a.tall else 188),
            (14.25, 219 if a.tall else 342),
            (14.82, 752 if a.tall else 1018),
        )
        p = mix(opening, target / key_width, s(b, 14.15, 14.70))
    return x, y, p


def demonstration(a, b, n):
    x, y, p = action_cam(a, b)
    hot = 0.65 * pulse(b, 2.04, 0.74) + 0.31 * pulse(b, 3.66, 0.94)
    a.studio(hot, 0.49 + 0.11 * math.cos(1.75 * b))
    digital = s(b, 3.92, 4.48)
    show = s(b, 3.30, 4.76)
    if b > 3.25:
        perspective(a, x, y, p, b)
        environment(a, b, show)
        if b > 7.5:
            statement(a, b)
        status(a, b, s(b, 3.59, 3.96))
        if b > 11.7:
            bar(a, b, 0, 155, 12, artwork(a, b), depart=13.535)
        a.pop()
    if digital < 1:
        a.overlay("opening", n, 1 - digital)
    if 4.39 < b < 14.3:
        p1 = s(b, 4.57, 5.92)
        p2 = s(b, 6.22, 7.43)
        p3 = s(b, 10.984, 11.88)
        p4 = s(b, 12.212, 13.52)
        startx = 0.181 * a.w
        cx = 8 - startx * (1 - p1) + p2 * (1 - p3) * a.w * 0.175 + p4 * (a.w * 0.217)
        cy = 12 + a.h * (0.59 if a.tall else 0.77) * (1 - p1) + p2 * (1 - p3) * a.h * 0.31 + p4 * a.h * 0.55
        cx += (
            -a.w * 0.105 * pulse(b, 5.05, 0.28)
            + a.w * 0.039 * pulse(b, 6.82, 0.32)
            + a.w * 0.055 * pulse(b, 11.28, 0.25)
        )
        cy += a.h * 0.121 * pulse(b, 11.28, 0.26)
        cursor = 1 - s(b, 6.86, 7.66) + s(b, 10.97, 11.39) - s(b, 12.98, 13.49)
        a.pointer(
            x + cx, y + cy, clamp(cursor) * (0.642 * p + 22), pulse(b, 6.009, 0.121) + pulse(b, 12.009, 0.114)
        )
    if b > 14.36:
        f = s(b, 14.595, 14.961)
        if f > 0:
            a.overlay("keys", n, f)
    a.lens(0.4)
