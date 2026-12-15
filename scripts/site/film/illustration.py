"""Shared vector drawing primitives for the Rebrab launch film.
Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import re
from functools import lru_cache
from io import BytesIO
from pathlib import Path

import numpy as np
import skia
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont
from PIL import Image, ImageFilter

SITE = Path(__file__).resolve().parents[3] / "site"
SYMBOLS = dict(re.findall(r'<symbol id="i-([a-z]+)"[^>]*>(.*?)</symbol>', (SITE / "index.html").read_text()))
TOOLS = ["cloud", "headphones", "notes", "cup", "key", "timer", "chart", "vpn"]
SYSTEM = ["moon", "batt", "wifi", "search", "controls"]
INK = "11141c"
SNOW = "fbfbfa"
WHITE = "ffffff"
BLUE = "0967d7"
SAMPLE = skia.SamplingOptions(skia.FilterMode.kLinear)


def clamp(x):
    return min(1, max(0, x))


def mix(a, b, amount):
    return a + (b - a) * amount


def phase(beat, start, duration):
    return clamp((beat - start) / duration)


def ease(beat, start, duration):
    t = phase(beat, start, duration)
    return t * t * t * (t * (6 * t - 15) + 10)


def glide(beat, start, duration):
    t = phase(beat, start, duration)
    return 1 - (1 - t) ** 4


def snap(beat, start, duration):
    t = phase(beat, start, duration) - 1
    return 1 + 2.12 * t**3 + 1.12 * t**2


def rgba(code, alpha=1):
    return min(255, round(255 * clamp(alpha))) << 24 | int(code, 16)


def paint(colour, alpha=1, width=0):
    p = skia.Paint(Color=rgba(colour, alpha), AntiAlias=True)
    if width:
        p.setStyle(skia.Paint.kStroke_Style)
        p.setStrokeWidth(width)
        p.setStrokeCap(skia.Paint.kRound_Cap)
        p.setStrokeJoin(skia.Paint.kRound_Join)
    return p


@lru_cache(maxsize=16)
def typeface(weight):
    # Use the site's local OFL font for every frame, independent of installed fonts.
    face = TTFont(SITE / "geist-latin.woff2")
    instantiateVariableFont(face, {"wght": weight}, inplace=True)
    face.flavor = None
    data = BytesIO()
    face.save(data)
    return skia.Typeface.MakeFromData(skia.Data.MakeWithCopy(data.getvalue()))


@lru_cache(maxsize=128)
def typography(label, size, weight=550, tracking=-0.046):
    font = skia.Font(typeface(weight), size)
    font.setSubpixel(True)
    font.setBaselineSnap(False)
    font.setHinting(skia.FontHinting.kNone)
    font.setLinearMetrics(True)
    pen, offsets = 0, []
    for advance in font.getWidths(font.textToGlyphs(label)):
        offsets.append(skia.Point(pen, 0))
        pen += advance + tracking * size
    return skia.TextBlob.MakeFromPosText(label, offsets, font), pen - tracking * size, font.getMetrics().fCapHeight


@lru_cache(maxsize=160)
def symbol(name, colour, filled):
    stroke = "none" if name == "mark" else "#" + colour
    fill = "#" + colour if filled or name == "mark" else "none"
    drawing = SYMBOLS[name].replace("currentColor", "#" + colour)
    svg = f'''<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"
     stroke="{stroke}" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.28"
     fill="{fill}">{drawing}</svg>'''
    return skia.SVGDOM.MakeFromStream(skia.MemoryStream(svg.encode()))


def rect(x, y, width, height):
    return skia.Rect.MakeXYWH(x, y, width, height)


def picture(source):
    return skia.Image.fromarray(
        np.ascontiguousarray(source.convert("RGBA")), colorType=skia.ColorType.kRGBA_8888_ColorType
    )


class Art:
    def __init__(self, width, source):
        self.width = width
        self.height = width * 9 // 16
        self.buffer = np.empty((self.height, width, 4), "uint8")
        self.surface = skia.Surface(self.buffer, colorType=skia.ColorType.kRGBA_8888_ColorType)
        self.c = self.surface.getCanvas()
        image = Image.open(source).convert("RGB")
        self.coast = picture(image)
        self.frost = picture(
            image.resize((960, 540), Image.Resampling.LANCZOS).filter(ImageFilter.GaussianBlur(18))
        )
        self.c.scale(width / 1920, width / 1920)

    def reset(self, colour=SNOW):
        self.c.clear(rgba(colour))

    def group(self, x, y, scale=1, angle=0):
        self.c.save()
        self.c.translate(x, y)
        self.c.scale(scale, scale)
        if angle:
            self.c.rotate(angle)

    def pop(self):
        self.c.restore()

    def box(self, x, y, w, h, radius, color, alpha=1, line=0):
        if w > 0 and h > 0 and alpha > 0:
            self.c.drawRoundRect(rect(x, y, w, h), radius, radius, paint(color, alpha, line))

    def line(self, x1, y1, x2, y2, colour, width, alpha=1):
        self.c.drawLine(x1, y1, x2, y2, paint(colour, alpha, width))

    def dot(self, x, y, radius, colour, alpha=1, line=0):
        if radius > 0:
            self.c.drawCircle(x, y, radius, paint(colour, alpha, line))

    def clip(self, x, y, w, h, radius=0):
        self.c.save()
        self.c.clipRRect(skia.RRect.MakeRectXY(rect(x, y, w, h), radius, radius), doAntiAlias=True)

    def text(self, label, x, y, size, colour=INK, weight=550, tracking=-0.046, align=0.5, alpha=1):
        if not label:
            return 0
        blob, width, height = typography(label, size, weight, tracking)
        self.c.drawTextBlob(blob, x - align * width, y + height / 2, paint(colour, alpha))
        return width

    def glyph(self, name, x, y, size, colour=INK, alpha=1, filled=False, angle=0):
        if size < 0.1 or alpha < 0.005:
            return
        self.group(x, y, size / 16, angle)
        self.c.translate(-8, -8)
        if alpha < 1:
            self.c.saveLayerAlpha(rect(-1, -1, 18, 18), int(255 * clamp(alpha)))
        symbol(name, colour, filled).render(self.c)
        if alpha < 1:
            self.pop()
        self.pop()

    def shade(self, x, y, w, h, r, dy=12, blur=28, alpha=0.19):
        p = paint("08112a", alpha)
        p.setMaskFilter(skia.MaskFilter.MakeBlur(skia.BlurStyle.kNormal_BlurStyle, blur))
        self.c.drawRoundRect(rect(x, y + dy, w, h), r, r, p)

    def wall(self, zoom=1, dx=0, dy=0, dim=0, blur=False):
        width = 1920 * zoom
        height = 1080 * zoom
        target = rect(960 - width / 2 + dx, 540 - height / 2 + dy, width, height)
        self.c.drawImageRect(self.frost if blur else self.coast, target, SAMPLE)
        if dim:
            self.box(0, 0, 1920, 1080, 0, "040d23", dim)

    def vignette(self, strength=0.54, top=False):
        """Hold type contrast over the reflection without flattening the sky."""
        positions = [(0, 535), (0, 66 if top else 946)]
        shade = skia.GradientShader.MakeLinear(
            [skia.Point(x, y) for x, y in positions],
            [rgba("020919", 0), rgba("020919", strength)],
        )
        self.c.drawRect(rect(0, 0, 1920, 1080), skia.Paint(Shader=shade))

    def glass(self, x, y, w, h, radius, amount=0.81, dark=False):
        self.shade(x, y, w, h, radius, dy=22, blur=41, alpha=0.28)
        self.shade(x, y, w, h, radius, dy=3, blur=6, alpha=0.08)
        self.clip(x, y, w, h, radius)
        self.c.drawImageRect(self.frost, rect(x, y, w, h), SAMPLE)
        self.box(x, y, w, h, 0, "101727" if dark else "f8f9ff", amount)
        self.pop()
        self.box(x + 1, y + 1, w - 2, h - 2, radius - 1, WHITE, 0.60 if not dark else 0.2, 2)

    def tray(self, x, y, progress=1, scale=1, dark=False, hover=-1):
        if progress <= 0.003:
            return
        self.group(x, y, scale * mix(0.89, 1, progress))
        w, h = 940, 146
        self.clip(-w * 0.5 - 100, -100, w + 200, h * min(progress, 1) + 100 + 100 * progress**5)
        self.glass(-w * 0.5, 0, w, h, 47, dark=dark)
        for i, name in enumerate(TOOLS):
            offset = (i - 3.5) * 111
            appear = glide(progress, 0.13 + i * 0.043, 0.58)
            if i == hover:
                self.box(offset - 52, 17, 104, 112, 30, "46557c", 0.21)
            self.glyph(name, offset, 73 + 28 * (1 - appear), 75 * appear, WHITE if dark else INK, appear)
        self.pop()
        self.pop()

    def pointer(self, x, y, click=None, scale=1):
        age = click if click is not None else 10
        press = max(0, 1 - abs(age - 0.025) / 0.19)
        if 0 <= age <= 0.7:
            self.dot(x, y, 18 + 74 * glide(age, 0, 0.7), WHITE, 1 - phase(age, 0, 0.65), 3)
        self.group(x, y, scale * (1 - press * 0.19), -6)
        arrow = skia.Path()
        arrow.moveTo(0, 0)
        for point in [(1, 71), (19, 53), (32, 83), (46, 77), (33, 49), (60, 49)]:
            arrow.lineTo(*point)
        arrow.close()
        p = paint("071229", 0.42)
        p.setMaskFilter(skia.MaskFilter.MakeBlur(skia.BlurStyle.kNormal_BlurStyle, 5))
        self.c.save()
        self.c.translate(0, 5)
        self.c.drawPath(arrow, p)
        self.pop()
        self.c.drawPath(arrow, paint(WHITE, 1, 8))
        self.c.drawPath(arrow, paint("111216"))
        self.pop()

    def row(self, x, y, size, names, progress=1, spacing=1.43, color=INK):
        for i, name in enumerate(names):
            self.glyph(name, x + (i - (len(names) - 1) / 2) * size * spacing, y, size * progress, color, progress)

    def title(self, words, beat, start, y=540, size=146, color=INK, duration=1.2):
        blob, width, height = typography(words, size, 580, -0.043)
        t = glide(beat, start, duration)
        self.clip(-50, y - size * 0.83, 2020, size * 1.54)
        self.c.drawTextBlob(blob, 960 - width / 2, y + height / 2 + (1 - t) * size * 1.4, paint(color, t))
        self.pop()
