#!/usr/bin/env python3
"""Render the 64-beat illustrated Rebrab film or a sheet of keyframes.
Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import subprocess
import wave
from argparse import ArgumentParser
from math import pi, sin
from pathlib import Path

from illustration import (
    BLUE,
    INK,
    SNOW,
    SYSTEM,
    TOOLS,
    WHITE,
    Art,
    clamp,
    ease,
    glide,
    mix,
    phase,
    snap,
)
from PIL import Image, ImageDraw

FPS = 60
BEATS = 64


class Film(Art):
    def opening(self, b):
        # Follow the strip at icon height, then pull back to see the entire row.
        self.reset()
        zoom = 1 + 2.75 * (1 - ease(b, 0.15, 4.0)) - 0.045 * phase(b, 4, 4)
        self.group(960, 540, zoom)
        self.c.translate(-910 + 808 * (1 - ease(b, -0.6, 4.5)), 0)
        for i, name in enumerate(TOOLS + SYSTEM):
            x = 113 + i * 132
            shift = 38 * sin((b * 0.97 - i * 0.32) * pi) * clamp((3.5 - b) / 3.5)
            self.glyph(name, x, shift, 88, INK)
        self.pop()
        # The desktop mask and its controls share the same pivot on the cut.
        t = ease(b, 3.30, 1.85)
        if t:
            w, h = 1920 * min(1, t * 1.52), 1080 * t
            self.clip(960 - w / 2, 540 - h / 2, w, h, 92 * (1 - t))
            self.bar_scene(b)
            self.pop()

    def mac(self, y=0, tray=0, select=0, hover=-1):
        # A close crop of the right side of the menu bar, with room for all eight tools.
        self.box(-100, y, 2120, 126, 0, "152857", 0.35)
        self.box(-100, y + 125, 2120, 1, 0, WHITE, 0.18)
        center = 1112
        for j, name in enumerate(SYSTEM):
            self.glyph(name, center + 126 + j * 105, y + 62, 79 if name == "batt" else 69, WHITE)
        self.text("9:41 AM", center + 695, y + 61, 46, WHITE, 530, -0.022)
        self.box(center - 52, y + 9, 104, 108, 24, WHITE, 0.32 * select)
        self.glyph("rb", center, y + 63, 76, WHITE, 1, select > 0.5)
        self.tray(center - 68, y + 149, tray, 1.07, hover=hover)

    def bar_scene(self, b):
        fall = ease(b, 6.95, 1.25)
        pull = ease(b, 9.9, 1.85)
        self.wall(1.17 + 0.065 * phase(b, 4, 11), -72 + 16 * phase(b, 4, 11), 70)
        bar_y = (1 - fall) * 467
        if bar_y > 0:
            self.box(0, 0, 1920, bar_y, 0, INK)
            self.clip(0, 0, 1920, bar_y)
            self.group(960, bar_y - 229, 1 + 0.03 * phase(b, 4, 3))
            self.glyph("mark", -270, 0, 138, WHITE)
            self.text("Rebrab", -176, -2, 141, WHITE, 630, -0.052, 0)
            self.pop()
            self.pop()
        pressed = glide(b, 8, 0.25) * (1 - ease(b, 9.45, 0.36))
        self.mac(y=bar_y, select=pressed)
        for i, name in enumerate(TOOLS):
            t = ease(b, 7.99 + 0.098 * (7 - i), 1.05)
            self.glyph(name, mix(105 + i * 125, 1112, t), bar_y + 62, 74 * (1 - t * 0.38), WHITE, 1 - t * t)
        # A highly legible title travels up from the dark edge, away from the sun.
        if b > 8.36:
            self.vignette(0.55 * glide(b, 8.35, 1.2))
            self.title("Make room.", b, 8.75, 748, 159, WHITE, 1.34)
        mx = mix(1520, 1111, ease(b, 5.15, 2.70))
        my = mix(1032, bar_y + 62, ease(b, 5.15, 2.60))
        self.pointer(mx + 520 * pull, my + 1110 * pull, b - 8, 1.06)
        if b > 11.1:
            self.box(0, 1080 * (1 - ease(b, 11.15, 0.85)), 1920, 1080, 0, SNOW)

    def click(self, b):
        self.reset()
        t = ease(b, 14.72, 1.35)
        self.group(960, 540, 1 + 0.04 * phase(b, 12, 4) + 0.08 * t)
        self.c.translate(-960, -540)
        self.glyph("rb", 960, 376, 148, INK)
        self.title("One click.", b, 12, 614, 140, INK, 0.86)
        self.pointer(1340 - 356 * ease(b, 12.7, 1.68), 906 - 508 * ease(b, 12.7, 1.68), b - 14.45, 1.22)
        self.pop()
        if t:
            self.clip(960 - 1020 * t, 366 - 410 * t, 2040 * t, 1210 * t, 125 * (1 - t))
            self.reveal(b)
            self.pop()

    def reveal(self, b):
        drift = phase(b, 15, 9)
        self.wall(1.15 + drift * 0.05, -48 + 60 * drift, 60 - 45 * drift)
        zoom = 1.7 - 0.7 * ease(b, 15, 2.0) + 0.092 * ease(b, 19.5, 2.8)
        center = mix(718, 1112, ease(b, 15, 2.0)) - 92 * ease(b, 19, 3)
        self.group(center, 0, zoom)
        self.c.translate(-1112, 0)
        t = snap(b, 17.93, 1.31)
        self.mac(tray=t, select=glide(b, 17.9, 0.26), hover=2 if b >= 20.2 else -1)
        self.pointer(1114 - 225 * ease(b, 18.55, 2.56), 74 + 170 * ease(b, 18.55, 2.56), b - 18, 0.96)
        self.pop()
        if b > 18.7:
            self.vignette(0.49 * glide(b, 18.7, 1.2))
            self.title("A second row.", b, 18.85, 822, 132, WHITE, 1.12)
        h = 1082 * ease(b, 23.12, 0.88)
        self.box(0, 1080 - h, 1920, h, 0, INK)

    def shortcut(self, b):
        # The shortcut is an example the user can assign. Press the two keys independently.
        self.reset(INK)
        self.title("Set a shortcut.", b, 24, 247, 125, WHITE, 0.94)
        leave = ease(b, 27.04, 0.86)
        for i, label in enumerate(["Option", "B"]):
            enter = snap(b, 24.16 + 0.28 * i, 0.92)
            press = ease(b, 25.74 + i * 0.21, 0.25) * (1 - ease(b, 26.18 + i * 0.21, 0.37))
            x = 853 if i == 0 else 1203
            width = 420 if i == 0 else 213
            top = 515 + (1 - enter) * 750 + press * 19 + leave * 590
            self.group(x, top + 100, 1 - 0.06 * press)
            self.box(-width / 2, -77, width, 219, 48, "05070d")
            self.box(-width / 2, -84, width, 215, 47, "838b9b")
            self.box(-width / 2, -101, width, 211, 46, "d9dce2")
            self.box(-width / 2 + 4, -101, width - 8, 200, 44, SNOW)
            self.box(-width / 2 + 8, -97, width - 16, 191, 41, WHITE, 1, 3)
            self.text(label, 0, -1, 77, INK, 560, -0.035)
            self.pop()
        self.pointer(1520 - 251 * ease(b, 24.45, 1.5), 1010 - 348 * ease(b, 24.4, 1.5), None, 1.05)
        if leave:
            self.clip(0, 1080 - 1080 * leave, 1920, 1080)
            self.pointer_bar(b)
            self.pop()

    def pointer_bar(self, b):
        d = phase(b, 27, 5)
        self.wall(1.58 - 0.28 * d, -250 + 215 * d, -50, 0.17)
        self.box(0, 0, 1920, 59, 0, "172958", 0.42)
        self.row(1596, 29, 36, ["rb"] + SYSTEM, color=WHITE)
        self.text("9:41 AM", 1820, 30, 24, WHITE, 500, -0.018)
        self.text("Finder", 78, 30, 25, WHITE, 650, -0.015)
        self.text("File    Edit    View    Go    Window    Help", 176, 30, 24, WHITE, 480, -0.015, 0)
        self.vignette(0.38)
        self.box(805, -34, 310, 89, 24, "07090e")
        x = mix(1280, 850, ease(b, 27.15, 1.45))
        y = mix(600, 331, ease(b, 27.15, 1.45))
        self.tray(910, 391, snap(b, 28.8, 1.1), 1.4, hover=4 if b > 30.15 else -1)
        self.title("Right at your pointer.", b, 28.48, 844, 108, WHITE, 1)
        self.pointer(x + 110 * ease(b, 29.43, 1.1), y + 134 * ease(b, 29.43, 1.1), None, 1.11)
        # The lens cuts through into the next shot.
        radius = 1250 * ease(b, 31.23, 0.77)
        self.dot(960, 540, radius, SNOW)

    def lens(self, b):
        self.reset()
        zoom = 1.58 - 0.58 * glide(b, 32, 1.02)
        self.glyph("search", 960, 358, 238 * zoom, INK)
        self.title("Find it by name.", b, 32, 655, 140, INK, 0.89)
        t = ease(b, 34.78, 1.22)
        if t:
            self.clip(960 - 1020 * t, 540 - 620 * t, 2040 * t, 1240 * t, 136 * (1 - t))
            self.search(b)
            self.pop()

    def search(self, b):
        zoom = 1 + 0.09 * phase(b, 35, 8)
        self.wall(1.36 - 0.09 * phase(b, 35, 8), -75, 76, 0.15)
        self.group(960, 540, zoom)
        self.c.translate(-960, -540)
        value = "cloud"[: sum(b >= t for t in (36.5, 37, 37.5, 38, 38.5))]
        extra = 1 - ease(b, 36.5, 0.75)
        y = 365 - extra * 76
        h = 297 + extra * 234
        self.glass(396, y, 1128, h, 61, 0.92)
        self.glyph("search", 480, y + 80, 65, "444c59")
        if value:
            width = self.text(value, 549, y + 76, 61, INK, 465, -0.036, 0)
        else:
            self.text("Search menu bar items", 549, y + 76, 58, "686e7a", 440, -0.028, 0)
            width = 0
        if b < 39.8 or int((b - 39.8) * 2) % 2:
            self.box(549 + width + 5, y + 46, 4, 69, 2, BLUE)
        self.line(433, y + 156, 1487, y + 156, "818ba3", 2, 0.32)
        self.clip(420, y + 172, 1080, h - 184, 36)
        for i, (glyph, name) in enumerate(
            [("cloud", "Cloud Sync"), ("headphones", "Headphones"), ("notes", "Notes")]
        ):
            ry = y + 226 + i * 117
            if not i:
                self.box(421, ry - 53, 1078, 106, 33, BLUE)
            self.glyph(glyph, 493, ry, 63, INK if i else WHITE)
            self.text(name, 563, ry, 44, INK if i else WHITE, 530, -0.025, 0)
            self.text("Hidden", 1441, ry, 35, "5b6576" if i else WHITE, 440, -0.018, 1, 0.94)
        self.pop()
        self.pop()
        if b > 39.33:
            hit = ease(b, 40.76, 0.25) * (1 - ease(b, 41.05, 0.37))
            self.group(960, 886 + 190 * (1 - glide(b, 39.4, 0.72)), 1 - 0.11 * hit)
            self.shade(-126, -52, 252, 111, 29)
            self.box(-126, -51, 252, 111, 29, "a4a8b1")
            self.box(-126, -59, 252, 108, 29, SNOW)
            self.text("Return", 0, -5, 44, INK, 550, -0.028)
            self.pop()
        t = ease(b, 41.25, 0.75)
        if t:
            self.box(0, 0, 1920, 1080, 0, INK, t)
            self.glyph("cloud", 960, 540, 180 * t, WHITE, t)

    def profiles(self, b):
        self.reset(INK)
        if b < 44:
            self.glyph("cloud", 960, 540, 180 + 40 * ease(b, 42, 1.85), WHITE)
            for i, name in enumerate(["headphones", "notes", "cup", "key", "timer", "chart"]):
                level = snap(b, 42.12 + (i % 3) * 0.18, 0.76)
                self.glyph(
                    name, 960 + (1 if i < 3 else -1) * (1 + (i % 3)) * 225 * level, 540, 149 * level, WHITE, level
                )
            return
        switch = ease(b, 47.72, 0.87)
        self.wall(1.13 + switch * 0.05, -57, 0, 0.17 + 0.24 * switch)
        self.box(0, 0, 1920, 1080, 0, "0a245b", 0.39 * switch)
        self.vignette(0.43, top=True)
        self.title("Switch profiles.", b, 44, 239, 133, WHITE, 0.95)
        self.glass(458, 413, 1004, 344, 62, 0.91)
        self.text("Home", 637, 513, 58, INK, 555, -0.034, 0)
        self.text("Work", 637, 656, 58, INK, 555, -0.034, 0)
        self.line(520, 586, 1402, 586, "9198aa", 2, 0.34)
        for i in [0, 1]:
            y = 513 + i * 143
            self.dot(556, y, 30, "73819c", 0.65, 2)
            p = switch if i else 1 - switch
            self.dot(556, y, 32 * p, BLUE)
            self.dot(556, y, 12 * p, WHITE)
            for j, name in enumerate([["headphones", "cup", "timer"], ["notes", "chart", "vpn"]][i]):
                self.glyph(name, 1115 + j * 108, y, 65, INK)
        self.pointer(1670 - 1107 * ease(b, 45.1, 2.55), 929 - 273 * ease(b, 45.1, 2.55), b - 47.8)
        if b >= 51:
            h = 1080 * ease(b, 51, 1)
            self.box(0, 1080 - h, 1920, h, 0, SNOW)

    def logo(self, b):
        self.reset()
        expansion = ease(b, 55.84, 1.29)
        lift = ease(b, 57.5, 1.37)
        cx, cy = 960 - 417 * expansion, 540 - 69 * lift
        if b < 56:
            for i, name in enumerate(TOOLS):
                sign = 1 if i > 3 else -1
                a = abs(i - 3.5)
                t = ease(b, 52.17 + (3.5 - a) * 0.44, 1.92)
                x = cx + sign * (a * 206 + 61) * (1 - t)
                self.glyph(name, x, cy, 132 * (1 - t * 0.62), INK, 1 - t * t, angle=sign * 13 * t)
        if b > 55.18:
            mark = snap(b, 55.18, 1)
            self.glyph("mark", cx, cy, 224 * mark, INK, mark)
        if expansion:
            self.clip(cx + 121, cy - 196, 801 * expansion, 410)
            self.text("Rebrab", cx + 141 - 215 * (1 - expansion), cy - 2, 221, INK, 630, -0.049, 0)
            self.pop()
        if lift:
            self.text(
                "Free and open source for Mac.", 960, 684 + 30 * (1 - lift), 54, "454955", 450, -0.028, 0.5, lift
            )
        site = glide(b, 59.1, 1.08)
        if site:
            self.text(
                "github.com/amanthanvi/rebrab-macos",
                960,
                941 + 14 * (1 - site),
                35,
                "565b65",
                460,
                -0.018,
                0.5,
                site,
            )

    def draw(self, b):
        self.c.save()
        if b < 8:
            self.opening(b)
        elif b < 12:
            self.bar_scene(b)
        elif b < 16:
            self.click(b)
        elif b < 24:
            self.reveal(b)
        elif b < 28:
            self.shortcut(b)
        elif b < 32:
            self.pointer_bar(b)
        elif b < 36:
            self.lens(b)
        elif b < 42:
            self.search(b)
        elif b < 52:
            self.profiles(b)
        else:
            self.logo(b)
        self.c.restore()
        self.surface.flushAndSubmit()
        return self.buffer


def contact_sheet(scene, path):
    beats = [
        0,
        0.85,
        2.5,
        4,
        5,
        7.25,
        8.74,
        10.4,
        13.1,
        15.48,
        16.8,
        18.52,
        20.7,
        23.5,
        25.4,
        26.3,
        28.4,
        30.6,
        32.7,
        35.5,
        36.1,
        37.3,
        39.1,
        40.9,
        42.9,
        44.85,
        47.3,
        49.3,
        52.5,
        54.5,
        56.2,
        61.8,
    ]
    sheet = Image.new("RGB", (4 * 400, 8 * 245), "#52565a")
    pen = ImageDraw.Draw(sheet)
    for i, b in enumerate(beats):
        x, y = 400 * (i % 4), 245 * (i // 4)
        sheet.paste(Image.fromarray(scene.draw(b)).resize((400, 225), Image.Resampling.LANCZOS), (x, y))
        pen.text((x + 4, y + 227), str(b), fill="white")
    sheet.save(path)


def encode(scene, music, output, crf):
    with wave.open(str(music), "rb") as f:
        duration = f.getnframes() / f.getframerate()
    count = round(duration * FPS)
    command = [
        "ffmpeg",
        "-nostdin",
        "-hide_banner",
        "-loglevel",
        "error",
        "-y",
        "-f",
        "rawvideo",
        "-pix_fmt",
        "rgba",
        "-s",
        f"{scene.width}x{scene.height}",
        "-r",
        str(FPS),
        "-i",
        "-",
        "-i",
        str(music),
        "-map",
        "0:v",
        "-map",
        "1:a",
        "-map_metadata",
        "-1",
        "-vf",
        (
            "scale=in_range=full:out_range=tv:out_color_matrix=bt709,format=yuv420p,"
            "setparams=range=limited:color_primaries=bt709:color_trc=bt709:colorspace=bt709"
        ),
        "-c:v",
        "libx264",
        "-preset",
        "medium",
        "-crf",
        str(crf),
        "-threads",
        "6",
        "-g",
        "120",
        "-colorspace",
        "bt709",
        "-color_primaries",
        "bt709",
        "-color_trc",
        "bt709",
        "-c:a",
        "aac",
        "-b:a",
        "224k",
        "-ar",
        "48000",
        "-movflags",
        "+faststart",
        str(output),
    ]
    with subprocess.Popen(command, stdin=subprocess.PIPE) as process:
        try:
            for i in range(count):
                process.stdin.write(memoryview(scene.draw(i * BEATS / count)))
        finally:
            process.stdin.close()
        if process.wait():
            raise SystemExit("The video encoder failed")
    print(f"{count} frames at {FPS} fps. {output.name} is {output.stat().st_size:,} bytes.")


if __name__ == "__main__":
    cli = ArgumentParser(description=__doc__)
    cli.add_argument("--art", type=Path, required=True, help="Full-size PNG from landscape.py --master")
    cli.add_argument("--width", type=int, choices=(640, 960, 1280, 1920, 2560, 3840), default=1920)
    cli.add_argument("--music", type=Path, help="A 64-beat stereo PCM WAV")
    cli.add_argument("--crf", type=int, default=17)
    cli.add_argument("--sheet", type=Path)
    cli.add_argument("--output", type=Path)
    args = cli.parse_args()
    if (not args.sheet and not args.output) or (args.output and not args.music):
        cli.error("Provide --sheet and/or both --music and --output.")
    film = Film(args.width, args.art)
    if args.sheet:
        contact_sheet(film, args.sheet)
    if args.output and args.music:
        encode(film, args.music, args.output, args.crf)
