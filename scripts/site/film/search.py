"""Shot two. A shortcut at the pointer and Search applying a saved profile.
Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

from desktop import artwork, bar, bar_items, chrome, environment
from graphics import FLAME, WHITE, paint, tint
from timing import (
    PITCH,
    SIZE,
    SYSTEM,
    WORK,
    coast,
    dolly,
    eased,
    mix,
    pulse,
    return_view,
    s,
    track,
)


def background(a, b):
    # The warm surface at the edge of the B key opens onto the same hue
    # on the desktop. Match the grain and focal plane before resolving it.
    w, h = a.w, a.h
    tall = a.tall
    cx, cy, p = return_view(b, tall)
    p *= 0.01
    wa = artwork(a, b)
    width = dolly(
        b,
        (18.25, 150000),
        (18.74, 45615),
        (19.248, 4983),
        (20.31, 3280 if tall else 2480),
        (21.3, 3100 if tall else 2400),
        (22.53, 3440 if tall else 2910),
        (24.72, 3670 if tall else 3320),
        (26.59, 3580 if tall else 3510),
        (27.63, wa[2] * p),
    )
    u = track(
        b,
        (18.23, 0.460),
        (18.78, 0.467),
        (20.1, 0.648 if tall else 0.527),
        (21.92, 0.677 if tall else 0.543),
        (23.28, 0.537 if tall else 0.535),
        (25.18, 0.487 if tall else 0.501),
        (27.27, 0.52),
    )
    v = track(b, (18.25, 0.64), (18.71, 0.642), (19.97, 0.525), (22.2, 0.495), (24.2, 0.516), (26.75, 0.567))
    align = s(b, 26.47, 27.72)
    x = mix(w * 0.5 - width * u, cx + wa[0] * p, align)
    y = mix(h * 0.5 - width * 0.6875 * v, cy + wa[1] * p, align)
    width = mix(width, wa[2] * p, align)
    return x, y, width, 0.6875 * width


POINTER_BAR = 19.458
BRIDGE = 21.61


def tray(a, b):
    px = a.w * (0.480 + 0.0197 * s(b, 19.48, 21.338))
    py = a.h * (0.498 - 0.012 * s(b, 20.048, 21.556))
    size = (1.015 if a.tall else 1.544) * (1 + 0.081 * s(b, 19.596, 21.44))
    return px, py, size


def mouse_bar(a, b, texture):
    px, py, size = tray(a, b)
    tipx = px + size * track(
        b, (18.753, -386), (19.15, -151), (19.442, -38), (20.39, -15), (21.08, 76), (21.693, 241), (22.07, 370)
    )
    tipy = py + size * track(
        b,
        (18.79, 146),
        (19.186, -49),
        (19.473, -115),
        (20.25, -112),
        (20.87, -97),
        (21.43, -155),
        (22.09, -319),
    )
    if b < BRIDGE:
        bar(a, b, px, py, POINTER_BAR, texture, size)
    fade = s(b, 18.887, 19.318) * (1 - s(b, 21.129, 21.81))
    a.pointer(tipx, tipy, 58 * size * fade, alpha=eased(fade, 0, 0.75))


def person(a, x, y, width, col=WHITE, alpha=1, fill="216fdb"):
    # An original stack of two profile cards.
    a.push(x, y, width / 64)
    a.box(-21, -29, 52, 39, 9, col, alpha, 4.2)
    a.box(-35, -18, 57, 44, 10, fill, alpha)
    a.box(-35, -18, 57, 44, 10, col, alpha, 4.2)
    a.dot(-6, -0.93, 6.5, col, alpha)
    a.box(-18, 9, 24, 9, 4.5, col, alpha)
    a.pop()


def return_symbol(a, x, y, alpha=1, col=WHITE):
    a.push(x, y)
    ink = paint(col, alpha, 3.8)
    for u, v, m, n in [(15, -11, 15, 3), (15, 3, -15, 3), (-15, 3, -6, -6), (-15, 3, -6, 12)]:
        a.c.drawLine(u, v, m, n, ink)
    a.pop()


def search_panel(a, b, texture):
    tall = a.tall
    w, h = a.w, a.h
    # The two commands share a glass silhouette. Match the exact projection,
    # texture, corner radius and shadow of the departing Bar on the first frame.
    reveal = s(b, BRIDGE, 22.809)
    hide = s(b, 28.012, 28.46)
    f = 1 - hide
    if f < 0.001:
        return
    # A keyboard search. The highlighted entry persists through filtering.
    letters = sum(b >= t for t in [24, 24.5, 25, 25.5])
    prompt = "work"[:letters]
    stroke = max(pulse(b, t + 0.041, 0.083) for t in (24, 24.5, 25, 25.5))
    center = w * 0.5
    baseY = h * (0.449 if tall else 0.402)
    x0, y0, scale = tray(a, b)
    cx = mix(x0, center, reveal) + track(
        b, (23.709, 0), (25.54, 32 if not tall else 5), (27.3, 11 if not tall else 2), (28.59, -4)
    )
    focus = 0.844 if tall else 1.16
    q = focus * (1 + 0.073 * s(b, 23.159, 25.742) - 0.028 * s(b, 26.055, 27.621) - 0.244 * hide)
    cy = mix(y0 - 24.5 * q, baseY, reveal) - 86 * hide
    px, py, pw, ph = texture
    a.push(cx, cy, q)
    if f < 1:
        a.layer(f)
    length = 1110
    left = -length / 2
    dismiss = s(b, 24.593, 24.978)
    body = 180 * s(b, 23.888, 24.224)
    second = 97 * s(b, 23.895, 24.268) * (1 - dismiss)
    base = -49
    height = 147 + body + second + 107 * s(b, 23.911, 24.262)
    ratio = scale / q
    width = mix(861 * ratio, length, reveal)
    fieldHeight = mix(134 * ratio, 147, reveal)
    fieldRadius = mix(43 * ratio, 61, reveal)
    top = 24.5 - fieldHeight * 0.5
    frosted = ((px - cx) / q, (py - cy) / q, pw / q, ph / q)
    chrome(a, -width / 2, top, width, fieldHeight, fieldRadius, b, texture=frosted)
    if height > 171:
        chrome(
            a,
            -width / 2,
            base + 161,
            width,
            height - 161,
            min(51, (height - 161) * 0.5),
            b,
            s(b, 23.931, 24.181),
            frosted,
        )
    if reveal < 1:
        a.clip(-width / 2, top, width, fieldHeight, fieldRadius)
        a.push(0, 24.5, ratio)
        bar_items(a, b, POINTER_BAR, retire=s(b, 21.681, 22.34))
        a.pop()
        a.pop()
    a.clip(-width / 2, top, width, height + base - top, fieldRadius)
    enter = coast(b, 22.053, 22.837)
    moving = left + 80 + 88 * (1 - enter)
    if enter > 0:
        a.icon(
            "search",
            moving,
            23 + 46 * (1 - enter),
            62 * (0.85 + 0.15 * enter),
            "e8e7e9",
            0.91 * enter,
            -16 * (1 - enter),
        )
    fieldX = left + 151
    if not prompt:
        a.text("Search menu bar items…", fieldX, 23, 64, 480, -0.038, "dfdee4", 0.801 * s(b, 22.374, 22.913), 0)
        lengthValue = 0
    else:
        lengthValue = a.text(prompt, fieldX, 23, 70, 510, -0.042, WHITE, 1, 0)
        a.dot(477, 23, 22, "eeeeef", 0.27)
        for j in (-1, 1):
            a.c.drawLine(468, 23 + 9 * j, 486, 23 - 9 * j, paint("f7f7f8", 0.87, 3.8))
    a.box(
        fieldX + lengthValue + 5,
        23 - 39 - 2 * stroke,
        5.7,
        78 + 4 * stroke,
        2.85,
        "52a5ff",
        s(b, 22.628, 23.057) * (1 - s(b, 27.363, 27.615)),
    )
    show = s(b, 23.944, 24.254)
    if show > 0:
        a.text("Profiles", left + 46, 151, 35, 590, -0.021, "eeeeee", 0.68 * show, 0)
        press = s(b, 27.187, 27.509) * (1 - s(b, 27.925, 28.202))
        hit = pulse(b, 28.014, 0.134)
        a.box(left + 22, 186, length - 44, 95, 23, tint("216fdb", "5caaff", hit), show)
        person(a, left + 85, 235, 54, WHITE, show)
        a.text("Work", left + 145, 231, 51, 642, -0.033, WHITE, show, 0)
        if second > 0.01:
            # Finish the row fade before the moving divider can cross its label.
            active = (1 - s(b, 24.49, 24.716)) * show
            person(a, left + 85, 331, 54, "eae9eb", 0.85 * active, "372e30")
            a.text("Weekend", left + 144, 328, 51, 504, -0.034, WHITE, active, 0)
        show *= s(b, 24.28, 24.48)
        fy = base + height - 53
        a.box(left + 32, fy - 36, length - 64, 1.6, 0.8, WHITE, 0.184 * show)
        a.text("Apply Profile", 424, fy, 37, 534, -0.027, WHITE, 0.86 * show, 1)
        a.push(482, fy - 1 + 3 * press, 1 + 0.284 * pulse(b, 27.424, 0.201) - 0.087 * press)
        a.box(-34.5, -25, 69, 51, 12, tint("eeeeff", "ffffff", press), (0.147 + 0.836 * press) * show)
        return_symbol(a, 0, 0, show, tint(WHITE, "18171c", press))
        a.pop()
    a.pop()
    if f < 1:
        a.pop()
    a.pop()


def confirmation(a, b):
    enter = coast(b, 28.210, 28.952)
    exit = s(b, 30.571, 31.485)
    opacity = s(b, 28.291, 28.656) * (1 - exit)
    if opacity <= 0:
        return
    # ProfileSwitchConfirmation supplies the exact confirmation.
    size = (0.982 if a.tall else 1.13) * (1.05 - 0.05 * enter - 0.038 * exit)
    x = a.w * 0.5
    y = a.h * (0.557 if a.tall else 0.601) + 72 * (1 - enter) - 98 * exit
    a.push(x, y, size)
    a.layer(opacity)
    chrome(a, -370, -65, 740, 130, 52, b)
    person(a, -289, 0, 59, fill="2e2c31")
    a.text("Profile “Work” applied", -225, 0, 54, 562, -0.039, WHITE, 1, 0)
    a.pop()
    a.pop()


def switched(a, b, n):
    x, y, p = return_view(b, a.tall)
    # The handoff to metal uses the same location and scale, even in portrait.
    a.push(x, y, p * 0.01)
    environment(a, b, 1 - s(b, 30.93, 32.54))
    digital = 1 - s(b, 31.51, 31.91)
    if digital > 0:
        for j, key in enumerate(SYSTEM):
            a.icon(key, (j + 1) * 100, 0, None, WHITE, digital)
        a.text("9:41 AM", 582, 0, 52, 570, -0.032, WHITE, digital, 0)
        a.icon("frame", 0, 0, None, FLAME, digital)
        a.clip(-900, -59, 859, 118)
        for j, key in enumerate(WORK):
            offset = 28.232 + 0.185 * j
            f = coast(b, offset, offset + 0.961)
            if f == 0:
                continue
            d = 100 * (j - len(WORK))
            mag = 1 + 0.12 * pulse(b, offset + 0.533, 0.183)
            distance = eased(-d * f, 40, 90)
            a.icon(
                key,
                d * f,
                -4 * (1 - f),
                SIZE[key] * 100 / PITCH * mag * (0.5 + 0.5 * f),
                WHITE,
                digital * distance,
            )
        a.pop()
    a.pop()
    confirmation(a, b)


def find(a, b, n):
    a.studio()
    if b < 27.773:
        texture = background(a, b)
        fade = s(b, 18.55, 18.99)
        x, y, w, h = texture
        a.image(a.ember, x, y, w, h)
        blur = 1 - s(b, 18.869, 19.538)
        if blur > 0:
            a.image(a.frost, x, y, w, h, blur)
        if b < 19:
            a.overlay("keys", n, 1 - fade)
        if 18.82 < b < 21.81:
            mouse_bar(a, b, texture)
    else:
        switched(a, b, n)
        texture = background(a, b)
    if BRIDGE <= b < 28.6:
        search_panel(a, b, texture)
    a.lens(0.382)
