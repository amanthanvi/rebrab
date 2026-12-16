"""Shared compositor and vector art. All drawing coordinates are in design pixels.
Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import json
from functools import lru_cache
from io import BytesIO

import numpy as np
import skia
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont
from PIL import Image, ImageFilter
from timing import PITCH, SITE, SIZE, clamp, dims, mix

WHITE = "fdfcfb"
FLAME = "ff5017"
SAMPLE = skia.SamplingOptions(skia.FilterMode.kLinear)
CUBIC = skia.SamplingOptions(skia.CubicResampler.Mitchell())


def color(code, alpha=1):
    return int(code, 16) | (round(255 * clamp(alpha)) << 24)


def tint(a, b, t):
    return "".join(f"{round(mix(int(a[i:i+2],16),int(b[i:i+2],16),clamp(t))):02x}" for i in (0, 2, 4))


def paint(col, alpha=1, stroke=0, sigma=0):
    ink = skia.Paint(Color=color(col, alpha), AntiAlias=True)
    if stroke > 0:
        ink.setStyle(skia.Paint.kStroke_Style)
        ink.setStrokeWidth(stroke)
        ink.setStrokeCap(skia.Paint.kRound_Cap)
        ink.setStrokeJoin(skia.Paint.kRound_Join)
    if sigma > 0:
        ink.setMaskFilter(skia.MaskFilter.MakeBlur(skia.BlurStyle.kNormal_BlurStyle, sigma))
    return ink


def ramp(stops):
    cols = [color(*i[1:]) for i in stops]
    locs = [i[0] for i in stops]
    return cols, locs


def linear(a, b, *stops):
    return skia.GradientShader.MakeLinear([a, b], *ramp(stops))


def radial(x, y, r, *stops):
    return skia.GradientShader.MakeRadial((x, y), r, *ramp(stops))


def rect(x, y, w, h):
    return skia.Rect.MakeXYWH(x, y, w, h)


def texture(image):
    return skia.Image.fromarray(
        np.asarray(image.convert("RGBA")), colorType=skia.ColorType.kRGBA_8888_ColorType
    )


def icon_paths(data):
    result = {}
    for key, parts in data.items():
        p = skia.Path()
        for part in parts:
            j = 0
            for h in part["end"]:
                p.addPoly([(x, -y) for x, y in part["xy"][j:h]], True)
                j = h
        result[key] = p
    return result


@lru_cache(maxsize=12)
def face(weight):
    font = TTFont(SITE / "geist-latin.woff2")
    instantiateVariableFont(font, {"wght": weight}, inplace=True)
    font.flavor = None
    raw = BytesIO()
    font.save(raw)
    return skia.Typeface.MakeFromData(skia.Data.MakeWithCopy(raw.getvalue()))


@lru_cache(maxsize=256)
def typeset(label, size, weight, tracking):
    font = skia.Font(face(weight), size)
    font.setSubpixel(True)
    font.setBaselineSnap(False)
    font.setHinting(skia.FontHinting.kNone)
    font.setEdging(skia.Font.Edging.kAntiAlias)
    font.setLinearMetrics(True)
    pen, x = 0, []
    for advance in font.getWidths(font.textToGlyphs(label)):
        x.append(skia.Point(pen, 0))
        pen += advance + tracking * size
    return skia.TextBlob.MakeFromPosText(label, x, font), pen - tracking * size, font.getMetrics().fCapHeight


@lru_cache(maxsize=4)
def read_image(path):
    image = skia.Image.MakeFromEncoded(skia.Data.MakeFromFileName(str(path)))
    if not image:
        raise ValueError(f"Cannot decode {path.name}")
    return image.makeRasterImage()


class Stage:
    def __init__(self, job, tall, side, take, proxies=False):
        self.w, self.h = dims(tall)
        self.tall = tall
        self.scale = side / 1920
        self.width, self.height = round(self.w * self.scale), round(self.h * self.scale)
        self.pixels = np.empty((self.height, self.width, 4), np.uint8)
        self.surface = skia.Surface(self.pixels, colorType=skia.ColorType.kRGBA_8888_ColorType)
        self.c = self.surface.getCanvas()
        self.paths = icon_paths(json.loads((job / "shapes.json").read_text()))
        self.directory = take / ("vertical" if tall else "wide")
        self.sources = {}
        self.proxies = proxies
        self.canvas = rect(0, 0, self.w, self.h)
        self.c.scale(self.scale, self.scale)
        wall = Image.open(job / "ember.png").convert("RGB")
        self.ember = texture(wall)
        thumb = wall.resize((1024, 704), Image.Resampling.LANCZOS)
        self.frost = texture(thumb.filter(ImageFilter.GaussianBlur(13.2)))
        self.defocus = texture(thumb.filter(ImageFilter.GaussianBlur(37)))
        self.cursor = skia.Path()
        self.cursor.addPoly(
            [(0, 0), (0, 61), (15.4, 45.45), (26.31, 71.16), (38.54, 65.81), (27.37, 40), (49.6, 40)], True
        )

    def push(self, x=0, y=0, scale=1, angle=0):
        self.c.save()
        self.c.translate(x, y)
        if angle:
            self.c.rotate(angle)
        if scale != 1:
            self.c.scale(scale, scale)

    def pop(self):
        self.c.restore()

    def clip(self, x, y, w, h, r=0):
        self.c.save()
        self.c.clipRRect(skia.RRect.MakeRectXY(rect(x, y, w, h), r, r), doAntiAlias=True)

    def layer(self, alpha):
        self.c.saveLayerAlpha(None, round(255 * clamp(alpha)))

    def box(self, x, y, w, h, r, col, alpha=1, stroke=0, blur=0):
        if alpha <= 0:
            return
        self.c.drawRoundRect(rect(x, y, w, h), r, r, paint(col, alpha, stroke, blur))

    def shade(self, shader, x=0, y=0, w=None, h=None, r=0, alpha=1, stroke=0):
        ink = paint("ffffff", alpha, stroke)
        ink.setShader(shader)
        self.c.drawRoundRect(rect(x, y, w or self.w, h or self.h), r, r, ink)

    def dot(self, x, y, r, col, alpha=1, stroke=0, blur=0):
        if alpha > 0 and r > 0:
            self.c.drawCircle(x, y, r, paint(col, alpha, stroke, blur))

    def text(self, label, x, y, size, weight=540, tracking=-0.036, col=WHITE, alpha=1, align=0.5):
        if not label or alpha <= 0:
            return 0
        blob, w, h = typeset(label, size, weight, tracking)
        self.c.drawTextBlob(blob, x - w * align, y + h / 2, paint(col, alpha))
        return w

    def icon(self, name, x, y, width=None, col=WHITE, alpha=1, angle=0):
        if alpha <= 0 or width == 0:
            return
        self.push(x, y, width or SIZE[name] * 100 / PITCH, angle)
        self.c.drawPath(self.paths[name], paint(col, alpha))
        self.pop()

    def pointer(self, x, y, size, press=0, angle=0, alpha=1):
        if alpha <= 0 or size <= 0:
            return
        self.push(x, y, (size / 71.16) * (1 - 0.106 * press), angle)
        self.push(0, 3.25)
        self.c.drawPath(self.cursor, paint("000000", alpha * 0.47, 8.3, 4.15))
        self.pop()
        self.c.drawPath(self.cursor, paint("ffffff", alpha, 7.6))
        self.c.drawPath(self.cursor, paint("080809", alpha, 0.76))
        self.c.drawPath(self.cursor, paint("080809", alpha))
        self.pop()

    def image(self, img, x, y, w, h, alpha=1, cubic=False):
        if alpha <= 0:
            return
        self.c.drawImageRect(img, rect(x, y, w, h), CUBIC if cubic else SAMPLE, paint("ffffff", alpha))

    def plate(self, name, n):
        directory = self.directory / name
        path = directory / f"{n:04d}.png"
        if self.proxies and not path.is_file():
            if name not in self.sources:
                self.sources[name] = [int(a.stem) for a in directory.glob("*.png")]
            index = min(self.sources[name], key=lambda i: abs(i - n))
            path = directory / f"{index:04d}.png"
        if not path.exists():
            raise FileNotFoundError(f"Missing {name} frame {n}")
        image = read_image(path)
        if not self.proxies and (image.width() != self.width or image.height() != self.height):
            raise ValueError("The plate and stage sizes differ")
        return image

    def overlay(self, name, n, alpha=1):
        if alpha <= 0:
            return
        self.image(self.plate(name, n), 0, 0, self.w, self.h, alpha)

    def studio(self, hot=0, shift=0.5):
        self.c.clear(color("050507"))
        self.shade(
            radial(
                0.51 * self.w,
                0.41 * self.h,
                0.52 * (self.w + self.h),
                (0, "27282c", 0.48),
                (0.75, "0c0c0f", 0.11),
                (1, "060607", 0),
            )
        )
        if hot > 0:
            self.shade(
                radial(
                    shift * self.w,
                    0.54 * self.h,
                    0.63 * min(self.w, self.h),
                    (0, "f34b0a", 0.182 * hot),
                    (0.50, "e63609", 0.055 * hot),
                    (1, "d42608", 0),
                )
            )

    def lens(self, intensity=0.45):
        self.shade(
            radial(
                0.5 * self.w,
                0.46 * self.h,
                0.566 * max(self.w, self.h),
                (0, "070408", 0),
                (0.66, "040304", 0.05 * intensity),
                (1, "030204", 0.73 * intensity),
            )
        )
