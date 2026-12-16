"""Build closed contours from Rebrab's original menu glyphs and the local OFL typeface.
Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import json
import re
import sys
from pathlib import Path
from xml.etree import ElementTree as ET

import numpy as np
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont
from shapely import affinity
from shapely.geometry import LineString, MultiPolygon, Point, Polygon, box
from shapely.geometry.polygon import orient
from shapely.ops import unary_union
from svgpathtools import Line, parse_path
from timing import SITE


def paths(d, scale=1):
    for p in parse_path(d).continuous_subpaths():
        line = []
        for c in p:
            n = 1 if isinstance(c, Line) else min(160, max(12, int(c.length() / scale * 18)))
            line.extend((c.point(t / n).real, c.point(t / n).imag) for t in range(n))
        line.append((p.end.real, p.end.imag))
        yield line


def rounded(x, y, w, h, r):
    r = min(r, w * 0.499999, h * 0.499999)
    inner = box(x + r, y + r, x + w - r, y + h - r)
    return inner.buffer(r, quad_segs=40) if r else inner


def glyph(xml, width=1.3):
    pieces = []
    name = xml.get("id")[2:]
    for elem in xml:

        def number(key, node=elem):
            return float(node.get(key, 0))

        def add(p, node=elem):
            if node.get("fill") or name == "mark":
                pieces.append(p)
            elif p.geom_type == "LineString":
                pieces.append(p.buffer(width / 2, quad_segs=32))
            else:
                pieces.append(p.boundary.buffer(width / 2, quad_segs=32))

        if elem.tag == "path":
            for pts in paths(elem.get("d")):
                add(Polygon(pts) if elem.get("fill") or name == "mark" else LineString(pts))
        if elem.tag == "circle":
            add(Point(number("cx"), number("cy")).buffer(number("r"), quad_segs=48))
        if elem.tag == "rect":
            add(rounded(number("x"), number("y"), number("width"), number("height"), number("rx")))
    p = unary_union(pieces)
    return affinity.scale(p, yfact=-1, origin=(0, 0))


def font_geometry(label, weight=550, tracking=-0.024):
    font = TTFont(SITE / "geist-latin.woff2")
    instantiateVariableFont(font, {"wght": weight}, inplace=True)
    upm = font["head"].unitsPerEm
    source = font.getGlyphSet()
    x, shapes = 0, []
    for char in label:
        character = source[font.getBestCmap()[ord(char)]]
        pen = SVGPathPen(source)
        character.draw(pen)
        # Geist overlaps outlines for some letters. Preserve the T crossbar
        # using TrueType's winding convention when two filled contours meet.
        outlines = [Polygon(pts) for pts in paths(pen.getCommands(), upm / 15)]
        dark = unary_union([c.buffer(0) for c in outlines if not c.exterior.is_ccw])
        holes = unary_union([c.buffer(0) for c in outlines if c.exterior.is_ccw])
        piece = dark.difference(holes)
        if not piece.is_empty:
            shapes.append(affinity.translate(piece, xoff=x))
        x += character.width + tracking * upm
    return unary_union(shapes)


def clean(shape):
    x0, y0, x1, y1 = shape.bounds
    t = 1 / max(x1 - x0, y1 - y0)
    return affinity.scale(
        affinity.translate(shape, xoff=-(x0 + x1) / 2, yoff=-(y0 + y1) / 2), t, t, origin=(0, 0)
    )


def mesh(p):
    o = orient(p, sign=1)
    raw = []
    for r in [o.exterior, *o.interiors]:
        pts = np.array(r.coords)[:-1].round(7)
        pts = pts[np.linalg.norm(pts - np.roll(pts, 1, axis=0), axis=1) > 1e-7]
        raw.append(pts)
    verts = np.vstack(raw)
    e = np.cumsum([len(a) for a in raw], dtype="uint32")
    return {"xy": verts.tolist(), "end": e.tolist()}


def emit(p, rounding=0):
    p = clean(p.buffer(0))
    if rounding:
        p = p.buffer(-rounding, quad_segs=32).buffer(rounding, quad_segs=32)
    # Roll hard exterior corners at a radius larger than the later bevel.
    # Tiny lettering uses an almost flat inlay and keeps the font outlines.
    p = p.simplify(0.000065, preserve_topology=True)
    if not p.is_valid or p.is_empty:
        raise ValueError("Bad contour")
    return [mesh(c) for c in (p.geoms if isinstance(p, MultiPolygon) else [p]) if c.area > 0.00001]


def build(dest):
    html = (SITE / "index.html").read_text(encoding="utf-8")
    shapes = {}
    for tag in re.findall(r"<symbol .+?</symbol>", html):
        xml = ET.fromstring(tag)
        name = xml.get("id")[2:]
        shapes[name] = emit(glyph(xml, 1.46), 0.017 if name == "mark" else 0.032)

    # Rebrab's rounded-square status icon, with a slightly heavier rim for the cutaway.
    def ring(w, r):
        return rounded(-0.5, -0.5, 1, 1, r).difference(rounded(-0.5 + w, -0.5 + w, 1 - 2 * w, 1 - 2 * w, r - w))

    shapes["frame"] = emit(ring(0.128, 0.289))
    shapes["frameInset"] = emit(ring(0.017, 0.265))
    fascia = rounded(-0.5, -0.5, 1, 1, 0.285)
    for i, w in enumerate([0.625, 0.48, 0.337]):
        rail = rounded(-w / 2, -0.042, w, 0.084, 0.042)
        shapes["rail" + str(i)] = emit(rail)
        slot = affinity.translate(rail.buffer(0.004, quad_segs=36), yoff=(1 - i) * 0.157)
        fascia = fascia.difference(slot)
    shapes["fascia"] = emit(fascia)
    shapes["squircle"] = emit(rounded(-0.5, -0.5, 1, 1, 0.285))
    shapes["corner"] = emit(rounded(-0.5, -0.5, 1, 1, 0.165))
    shapes["pointer"] = emit(
        Polygon(
            [
                (0, 0),
                (0.029, -1),
                (0.273, -0.749),
                (0.463, -1.186),
                (0.66, -1.101),
                (0.47, -0.666),
                (0.83, -0.666),
            ]
        ),
        0.02,
    )
    for t in ["B", "option", "Rebrab"]:
        shapes["type_" + t] = emit(font_geometry(t, 615 if len(t) > 1 and t[0].isupper() else 475))
    shapes["option"] = emit(
        unary_union(
            [
                LineString([(0, 0.6), (0.32, 0.6), (0.73, 0), (1.03, 0)]).buffer(
                    0.049, cap_style="flat", join_style="mitre"
                ),
                box(0.65, 0.56, 1.026, 0.65),
            ]
        )
    )
    dest.write_text(json.dumps(shapes, separators=(",", ":")))
    print(
        "Constructed",
        len(shapes),
        "solid glyphs with",
        sum(len(p["xy"]) for a in shapes.values() for p in a),
        "contour vertices",
    )


if __name__ == "__main__":
    build(Path(sys.argv[1]))
