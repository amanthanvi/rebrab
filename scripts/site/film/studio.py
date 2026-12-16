"""Rebrab studio. Run in Blender 5.3 in background mode.
Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import argparse
import json
import math
import sys
import time
from math import cos, pi, sin
from math import radians as rad
from pathlib import Path

import bpy
from mathutils import Matrix, Quaternion, Vector
from mathutils.geometry import tessellate_polygon

# Blender runs the script outside of Python's usual module search path.
sys.path.insert(0, str(Path(__file__).resolve().parent))
from timing import (
    BADGE,
    DOWN,
    HIDDEN,
    PITCH,
    PLATES,
    RAILS,
    ROW,
    SIZE,
    SYSTEM,
    UP,
    WORK,
    dims,
    dolly,
    eased,
    frame_no,
    key_span,
    lockup,
    mix,
    music,
    open_view,
    pulse,
    return_view,
    s,
    track,
)


def rgb(code):
    def ch(i):
        v = int(code[i : i + 2], 16) / 255
        return v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4

    return (ch(0), ch(2), ch(4), 1)


def studio(settings):
    global sc, cam, shapes
    bpy.ops.wm.read_factory_settings(use_empty=True)
    sc = bpy.context.scene
    sc.render.engine = "CYCLES"
    prefs = bpy.context.preferences.addons["cycles"].preferences
    if not settings.cpu:
        prefs.compute_device_type = "METAL"
        prefs.refresh_devices()
        for x in prefs.devices:
            x.use = x.type == "METAL"
        if not any(x.use for x in prefs.devices):
            raise RuntimeError("No Metal device available. Use --cpu instead.")
        sc.cycles.device = "GPU"
    sc.cycles.samples = settings.samples
    sc.cycles.use_adaptive_sampling = True
    sc.cycles.adaptive_threshold = 0.025
    sc.cycles.adaptive_min_samples = min(settings.samples, 6)
    sc.cycles.use_denoising = settings.samples > 5
    sc.cycles.max_bounces = 4
    sc.cycles.diffuse_bounces = 1
    sc.cycles.glossy_bounces = 3
    sc.cycles.transmission_bounces = 3
    sc.cycles.transparent_max_bounces = 3
    sc.cycles.sample_clamp_indirect = 4
    sc.cycles.caustics_reflective = False
    sc.cycles.caustics_refractive = False
    sc.cycles.blur_glossy = 0.5
    sc.render.use_persistent_data = True
    sc.render.resolution_x, sc.render.resolution_y = (settings.width, round(settings.width * 9 / 16))[
        :: (-1 if settings.tall else 1)
    ]
    sc.render.resolution_percentage = 100
    sc.render.fps = 60
    sc.render.image_settings.file_format = "PNG"
    sc.render.image_settings.color_mode = "RGBA"
    sc.render.image_settings.color_depth = "8"
    sc.render.image_settings.compression = 16
    sc.render.film_transparent = True
    sc.view_settings.view_transform = "AgX"
    sc.view_settings.look = "AgX - Medium High Contrast"
    sc.view_settings.exposure = -0.36
    sc.world = bpy.data.worlds.new("Studio reflections")
    sc.world.use_nodes = True
    sc.world.node_tree.nodes["Background"].inputs[0].default_value = (0.014, 0.015, 0.019, 1)
    c = bpy.data.cameras.new("Optics")
    cam = bpy.data.objects.new("Camera", c)
    sc.collection.objects.link(cam)
    sc.camera = cam
    c.sensor_fit = "HORIZONTAL"
    c.sensor_width = 36
    c.lens = 70
    c.clip_start = 0.012
    c.clip_end = 1000
    shapes = json.loads((settings.dest / "shapes.json").read_text())


def coat(name, col, m=0.0, r=0.4, c=0.0, cr=0.12, grain=0, emit=0):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    nodes = mat.node_tree.nodes
    link = mat.node_tree.links.new
    bs = nodes.get("Principled BSDF")
    bs.inputs["Base Color"].default_value = rgb(col)
    bs.inputs["Metallic"].default_value = m
    bs.inputs["Roughness"].default_value = r
    bs.inputs["Coat Weight"].default_value = c
    bs.inputs["Coat Roughness"].default_value = cr
    if emit:
        bs.inputs["Emission Color"].default_value = rgb(col)
        bs.inputs["Emission Strength"].default_value = emit
    if grain:
        tc = nodes.new("ShaderNodeTexCoord")
        ns = nodes.new("ShaderNodeTexNoise")
        ns.inputs["Scale"].default_value = 165
        ns.inputs["Detail"].default_value = 1.5
        ns.inputs["Roughness"].default_value = 0.66
        link(tc.outputs["Object"], ns.inputs["Vector"])
        b = nodes.new("ShaderNodeBump")
        b.inputs["Strength"].default_value = grain
        b.inputs["Distance"].default_value = 0.0015
        link(ns.outputs["Fac"], b.inputs["Height"])
        link(b.outputs["Normal"], bs.inputs["Normal"])
    return mat


def materials():
    global titanium, oxide, ceramic, lacquer, black, glass, silver, rim, hot, graphite, dark, letter
    titanium = coat("Satin titanium", "c3c3c6", 0.97, 0.216, 0.08, 0.145, 0.17)
    silver = coat("Brushed silver", "d3d5d9", 0.95, 0.264, 0.22, 0.125, 0.085)
    ceramic = coat("Enamel", "d8d8d7", 0.28, 0.29, 0.4, 0.15, 0.018)
    oxide = coat("Orange anodized", "fc4605", 0.67, 0.255, 0.20, 0.15, 0.09)
    lacquer = coat("Signal", "ff3d02", 0.29, 0.244, 0.51, 0.1, 0.05, 0.24)
    hot = coat("Amber lens", "ff3002", 0.07, 0.19, 0.49, 0.082, 0, 1.55)
    rim = coat("Nickel", "cbcace", 1, 0.087, 0.24, 0.092, 0.022)
    graphite = coat("Anodized graphite", "34373e", 0.9, 0.295, 0.2, 0.17, 0.3)
    glass = coat("Black crystal", "0a0b0e", 0.47, 0.125, 0.6, 0.078)
    black = coat("Ebonite", "121316", 0.39, 0.366, 0.25, 0.21, 0.12)
    dark = coat("Studio", "101015", 0.07, 0.456, 0, 0, 0.1)
    letter = coat("Inlay", "ede9e1", 0.12, 0.38, 0.25, 0.16, 0, 0.36)


def block(name, data, parent=None):
    obj = bpy.data.objects.new(name, data)
    sc.collection.objects.link(obj)
    if parent:
        obj.parent = parent
    return obj


def finish(name, verts, faces, mat, edge=0, segments=8, parent=None, glint=None):
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(verts, [], faces)
    mesh.update()
    mesh.materials.append(mat)
    if glint:
        mesh.materials.append(glint)
    obj = block(name, mesh, parent)
    for p in mesh.polygons:
        p.use_smooth = True
    if edge > 0:
        b = obj.modifiers.new("Machined edge", "BEVEL")
        b.width = edge
        b.segments = segments
        b.limit_method = "ANGLE"
        b.angle_limit = 0.55
        b.use_clamp_overlap = False
        b.harden_normals = True
        if glint:
            b.material = 1
    w = obj.modifiers.new("Planar normals", "WEIGHTED_NORMAL")
    w.keep_sharp = True
    w.weight = 45
    w.thresh = 0.01
    return obj


def solid(name, size, depth, mat, edge, loc=(0, 0, 0), parent=None, glint=None, steps=8):
    # Every front and back outline is a constant-distance offset of its
    # corresponding profile. Sweep the bevel along the perimeter before
    # triangulating the caps so no diagonal can split the rolled highlights.
    vs, fs, normals, shine = [], [], [], []
    r = min(0.028 * size, edge, 0.49 * depth)
    for part in shapes[name]:
        k = len(vs)
        xy = part["xy"]
        n = len(xy)
        indic = []
        vectors = []
        lo = 0
        for end in part["end"]:
            for j in range(lo, end):
                a, p, b = xy[end - 1 if j == lo else j - 1], xy[j], xy[lo if j == end - 1 else j + 1]
                ux = p[0] - a[0]
                uy = p[1] - a[1]
                vx = b[0] - p[0]
                vy = b[1] - p[1]
                u = math.hypot(ux, uy)
                v = math.hypot(vx, vy)
                ux /= u
                uy /= u
                vx /= v
                vy /= v
                m = max(0.18, 1 + ux * vx + uy * vy)
                nx, ny = -(uy + vy) / m, (ux + vx) / m
                h = math.hypot(nx, ny)
                vectors.append((nx, ny, nx / h, ny / h))
                indic.append((j, lo if j == end - 1 else j + 1))
            lo = end
        profile = [(-1, -pi / 2 + j * (pi / 2) / steps) for j in range(steps + 1)]
        profile += [(1, j * (pi / 2) / steps) for j in range(steps + 1)]
        if r == 0:
            profile = [(-1, -pi / 2), (1, pi / 2)]
        for layer, (sgn, theta) in enumerate(profile):
            c = cos(theta)
            s = sin(theta)
            inset = r * (1 - c)
            z = sgn * (depth / 2 - r) + r * s
            for (x, y), (nx, ny, tx, ty) in zip(xy, vectors):
                vs.append((x * size + nx * inset, y * size + ny * inset, z))
                normals.append((-tx * c, -ty * c, s))
            if layer:
                start = k + (layer - 1) * n
                for j, h in indic:
                    fs.append((start + j, start + h, start + h + n, start + j + n))
                    if layer not in (steps + 1,) and glint:
                        shine.append(len(fs) - 1)
        top = k + n * (len(profile) - 1)
        contours = []
        i = 0
        for e in part["end"]:
            contours.append([Vector(v[:2]) for v in vs[k + i : k + e]])
            i = e
        cap = []
        for tri in tessellate_polygon(contours):
            a, b, c = (vs[k + i] for i in tri)
            d = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
            if abs(d) > 1e-14:
                cap.append(tri if d > 0 else tri[::-1])
        fs.extend(tuple(k + q for q in reversed(a)) for a in cap)
        fs.extend(tuple(top + q for q in a) for a in cap)
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(vs, [], fs)
    mesh.update()
    mesh.materials.append(mat)
    if glint:
        mesh.materials.append(glint)
    mesh.polygons.foreach_set("use_smooth", [True] * len(fs))
    if shine:
        for j in shine:
            mesh.polygons[j].material_index = 1
    mesh.normals_split_custom_set_from_vertices(normals)
    obj = block(name, mesh, parent)
    obj.location = loc
    return obj


def box(name, loc, dim, mat, edge=0.02, parent=None, glint=None, steps=8):
    w, h, d = [v * 0.5 for v in dim]
    vs = [(x, y, z) for z in [-d, d] for x, y in [(-w, -h), (w, -h), (w, h), (-w, h)]]
    fs = [(3, 2, 1, 0), (4, 5, 6, 7)] + [(i, (i + 1) % 4, (i + 1) % 4 + 4, i + 4) for i in range(4)]
    o = finish(name, vs, fs, mat, edge, steps, parent, glint)
    o.location = loc
    return o


def orient(obj, at, roll=0):
    obj.rotation_mode = "QUATERNION"
    z = (obj.location - Vector(at)).normalized()
    u = Vector((0, 1, 0)) if abs(z.y) < 0.999 else Vector((0, 0, 1))
    x = u.cross(z).normalized()
    y = z.cross(x).normalized()
    obj.rotation_quaternion = Matrix((x, y, z)).transposed().to_quaternion() @ Quaternion((0, 0, 1), rad(roll))
    return obj


def look(position, at, lens=70, roll=0, aperture=0, focus=None):
    cam.location = position
    orient(cam, at, roll)
    cam.data.lens = lens
    cam.data.dof.use_dof = bool(aperture)
    if aperture:
        cam.data.dof.aperture_fstop = aperture
        cam.data.dof.aperture_blades = 9
        cam.data.dof.focus_distance = (Vector(focus or at) - cam.location).length


def panel(name, xyz, wh, watts, col="ffffff", at=(0, 0, 0), roll=0):
    link = bpy.data.lights.new(name, type="AREA")
    link.energy = watts
    link.shape = "RECTANGLE"
    link.size = wh[0]
    link.size_y = wh[1]
    link.color = rgb(col)[:3]
    o = block(name, link)
    o.location = xyz
    return orient(o, at, roll)


def rig():
    global lights
    lights = [
        panel("Strip A", (-1.5, 4, 1.8), (14, 1.95), 410, "f4f5ff", roll=12),
        panel("Strip B", (4.8, 1.75, -1.6), (10, 0.76), 525, "eceaff", roll=44),
        panel("Long catch", (-6, -0.7, 1.5), (6, 0.32), 190, "fdede2", roll=84),
        panel("Window", (-3.7, -2, 5.6), (8, 3.75), 260, "fffaf1", roll=36),
        panel("Bounce", (2.9, -3.5, -1.1), (9, 1.5), 285, "ff440b", roll=-12),
        panel("Razor", (0.45, 1.33, 5.6), (0.45, 8), 90, "ffffff", roll=54),
    ]


def emblem(loc=(0, 0, 0)):
    root = block("Hero", None)
    root.location = loc
    solid("frame", 1.22, 0.3, lacquer, 0.042, (0, 0, 0), root)
    solid("frameInset", 1.21, 0.018, hot, 0.004, (0, 0, -0.063), root)
    solid("frame", 1.192, 0.064, oxide, 0.012, (0, 0, -0.177), root)
    return root


def lineup():
    global hero, symbols
    rig()
    hero = emblem()
    symbols = {}
    for i, key in enumerate(ROW):
        if key == "frame":
            continue
        x = (i - len(HIDDEN)) * PITCH
        o = solid(key, SIZE[key], 0.23, titanium, 0.030, (x, 0, 0), glint=rim, steps=10)
        symbols[key] = o
    lights.append(panel("Sweep", (-4.5, 1, 4.6), (2.1, 9), 100, "fff9ef", roll=16))
    lights.append(panel("Blend", (0, 0.1, 8.4), (48, 10), 1, "ffffff", roll=0))


def keyframe(o, *properties):
    for name in properties:
        o.keyframe_insert(data_path=name, frame=k)


def expose(cam):
    keyframe(cam, "location", "rotation_quaternion")
    keyframe(cam.data, "lens")
    keyframe(cam.data.dof, "focus_distance", "aperture_fstop")


def move_light(index, loc, at, roll, power):
    l = lights[index]
    l.location = loc
    orient(l, at, roll)
    l.data.energy = power
    keyframe(l, "location", "rotation_quaternion")
    keyframe(l.data, "energy")


def opening(b, tall):
    w, h = dims(tall)
    sx, sy, scale = open_view(b, tall)
    # Travel along the extruded icons. A rack focus leads each change of subject.
    tx = track(
        b,
        (-1, -4.82),
        (-0.36, -3.99),
        (0.026, -3.54),
        (0.44, -2.81),
        (0.996, -1.77),
        (1.45, -1.02),
        (1.98, -0.075),
        (2.46, 0.025),
        (3.19, 0),
    )
    ty = track(b, (-0.86, 0.34), (0.03, 0.016), (0.76, -0.062), (1.84, -0.012), (2.45, 0.058), (3.23, 0))
    width = dolly(
        b, (-0.72, 1.68), (0.0, 2.60), (0.67, 2.62), (1.15, 2.47), (1.79, 2.57), (2.07, 1920 * PITCH / 1284)
    )
    if tall:
        width *= track(b, (-0.5, 0.62), (1, 0.65), (2.07, 1080 / 1920 * 1284 / 1305))
    if b >= 2.07:
        width = w * PITCH / scale
    x = tx + (0.5 * w - sx) * PITCH / scale
    y = ty + (sy - 0.5 * h) * PITCH / scale
    z = 0.122
    at = (x, y, z)
    az = rad(track(b, (-1, -57), (0, -44), (1, -44), (1.9, -34), (2.52, -11), (3.31, 0)))
    el = rad(track(b, (-1, 19), (0, 9), (1, 8.5), (1.9, -7.6), (2.77, 2), (3.35, 0)))
    roll = track(b, (-0.95, -19), (0.12, -13), (1.1, -6), (2.13, 5), (3.42, 0))
    lens = track(b, (-0.61, 52), (0.62, 59), (1.97, 65), (3.28, 56)) * (1.39 if tall else 1)
    r = width * lens / 36
    pos = Vector(at) + r * Vector((sin(az) * cos(el), sin(el), cos(az) * cos(el)))
    focus = track(
        b, (-0.81, -3.8), (-0.1, -3.54), (0.24, -3.51), (0.84, -1.78), (1.27, -1.75), (1.84, -0.015), (2.03, 0)
    )
    focus = Vector((focus, 0.0, 0.114))
    aperture = dolly(
        b, (-0.65, 0.42), (0.0, 0.62), (1.06, 0.53), (1.96, 0.69), (2.67, 1.67), (3.29, 6.3), (4.24, 14)
    )
    look(pos, at, lens, roll, aperture)
    # Focus measured along the optical axis, independent of the target's screen position.
    cam.data.dof.focus_distance = mix(
        (Vector(pos) - focus).dot((Vector(pos) - Vector(at)).normalized()), r, s(b, 2.24, 3.38)
    )
    expose(cam)
    # A travelling strip exposes the inner lip of each icon as it goes by.
    glint = track(b, (-0.75, -7.55), (0.05, -1.65), (1, 1.95), (2, 3.9), (3.05, 4.8), (4.5, 10))
    settle = s(b, 2.67, 4.04)
    move_light(0, (-3 + 1.33 * b, 4.9, 0.23 + 0.8 * b), (tx, 0, 0), 11 - 3 * b, 390 + 170 * settle)
    move_light(3, (-6.6 + 1.4 * b, -3.25, 5.74), (tx, 0, 0), 33, 240 + 450 * settle)
    move_light(5, (-1.6 + 1.45 * b, 1.29, 5.6), (tx, 0, 0), 55 - 8 * b, 65 + 48 * pulse(b, 1, 0.3))
    move_light(
        6,
        (glint, 0.54, 4.36),
        (tx, 0, 0),
        28 - 13 * b,
        20 + 100 * pulse(b, 0.11, 0.42) + 160 * pulse(b, 0.99, 0.38) + 145 * pulse(b, 2, 0.29),
    )
    move_light(7, (0, 0.1, 8.4), (0, 0, 0), 0, 1 + 3700 * settle)
    hero.rotation_euler = (
        rad(7.5 * (1 - s(b, 1.61, 2.62))),
        rad(5 - 13 * s(b, 1.3, 2.05) + 8 * s(b, 2.05, 3.12)),
        0,
    )
    keyframe(hero, "rotation_euler")


def keycap(name, width, height, face, under, radius, root):
    """A loft through the injection-moulded shell. Pull the crown down
    towards the centre rather than trying to bend a subdivided cube."""
    vs, fs, ms = [], [], []
    arc = 28

    # The shallow trough is cut on both axes.
    def layer(hw, hh, r, z, sag=0, m=0):
        begin = len(vs)
        for j in range(4):
            cx = (hw - r) * (1 if j in (0, 3) else -1)
            cy = (hh - r) * (1 if j in (0, 1) else -1)
            for i in range(arc):
                t = 0.5 * pi * (j + i / (arc - 1))
                x = cx + r * cos(t)
                y = cy + r * sin(t)
                vs.append((x, y, z + sag * (0.32 * (x / width) ** 2 + 0.85 * (y / height) ** 2)))
        if begin:
            n = 4 * arc
            for i in range(n):
                a = begin + i
                d = begin + (i + 1) % n
                fs.append((a - n, d - n, d, a))
                ms.append(m)
        else:
            fs.append(tuple(reversed(range(len(vs)))))
            ms.append(1)

    def path(inset, z, m=0):
        layer(0.5 * width - inset, 0.5 * height - inset, radius - inset, z, 0, m)

    path(0.045, -0.278)
    path(0.023, -0.274, 1)
    path(0.009, -0.262, 1)
    path(0.002, -0.239, 1)
    path(0, -0.205, 1)
    path(0.002, -0.167, 1)
    path(0.004, -0.151, 2)
    path(0.005, -0.143, 0)
    path(0.018, 0.02)
    path(0.033, 0.084)
    path(0.039, 0.116)
    path(0.049, 0.143)
    path(0.064, 0.165)
    path(0.082, 0.18)
    path(0.104, 0.19)
    path(0.126, 0.195)
    for j in range(24):
        f = 1 - (j + 0.5) / 24
        layer((0.5 * width - 0.13) * f, (0.5 * height - 0.13) * f, (radius - 0.13) * f, 0.178, 0.079)
    fs.append(tuple(range(len(vs) - 4 * arc, len(vs))))
    ms.append(0)
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata(vs, [], fs)
    mesh.update()
    for m in [face, under, rim]:
        mesh.materials.append(m)
    mesh.polygons.foreach_set("use_smooth", [True] * len(fs))
    mesh.polygons.foreach_set("material_index", ms)
    return block(name, mesh, root)


def switch_ring(name, w, h, depth, radius, z, mat, root):
    # Rounded switch collars follow the plan of the cap. The light guide
    # sits between the sprung cover and the stationary socket.
    count = 28
    vs = []
    fs = []
    for dz in [-depth * 0.5, depth * 0.5]:
        for j in range(4):
            x0 = (w * 0.5 - radius) * (1 if j in (0, 3) else -1)
            y0 = (h * 0.5 - radius) * (1 if j in (0, 1) else -1)
            for i in range(count):
                a = 0.5 * pi * (j + i / (count - 1))
                vs.append((x0 + radius * cos(a), y0 + radius * sin(a), z + dz))
    m = len(vs) // 2
    fs = [tuple(reversed(range(m))), tuple(range(m, m * 2))]
    for i in range(m):
        k = (i + 1) % m
        fs.append((i, k, m + k, m + i))
    return finish(name, vs, fs, mat, min(depth * 0.43, 0.023), 7, root)


def keyboard():
    global option, bcap, b_letter, signal_inlay, switch_lights
    rig()
    option = block("Option", None)
    bcap = block("B", None)
    switch_lights = []
    for root, width, mat, base, label in [
        (option, 2.05, coat("Midnight PBT", "24262b", 0.26, 0.294, 0.21, 0.195, 0.56), graphite, "Modifier"),
        (bcap, 1.86, coat("Flame PBT", "ff4b03", 0.15, 0.30, 0.27, 0.17, 0.58, 0.235), oxide, "Action"),
    ]:
        keycap(label, width, 1.86, mat, base, 0.38, root)
        # The switch well stays in place when the cap travels down.
        center = -1.09 if root == option else 1.05
        switch = block("Switch", None)
        switch.location = (center, 0, 0)
        lamp = coat("Guide " + label, "ff4a07" if root == bcap else "ffd1ad", 0.11, 0.22, 0.43, 0.082, 0, 0.18)
        switch_lights.append(lamp)
        switch_ring("Bed", width - 0.038, 1.822, 0.139, 0.347, -0.714, graphite, switch)
        switch_ring("Rim", width - 0.052, 1.808, 0.035, 0.337, -0.662, rim, switch)
        switch_ring("Diffuser", width - 0.105, 1.755, 0.083, 0.319, -0.608, lamp, switch)
        switch_ring("Shoulder", width - 0.185, 1.675, 0.072, 0.273, -0.566, black, switch)
        switch_ring(
            "Travel", width - 0.436, 1.424, 0.068, 0.247, -0.495, oxide if root == bcap else graphite, switch
        )
        switch_ring("Spring cover", width - 0.557, 1.303, 0.265, 0.225, -0.384, black, root)
    # The lettering follows the dish. A thin deposit reads as a pad print.
    signal_inlay = coat("Action legend", "fff6e5", 0.18, 0.32, 0.21, 0.17, 0, 0.51)
    b_letter = solid("type_B", 0.736, 0.0055, signal_inlay, 0.001, (0, 0, 0.18), bcap)
    opt_symbol = solid("option", 0.56, 0.0055, letter, 0.0009, (0.382, 0.373, 0.18), option)
    opt_name = solid("type_option", 1.087, 0.0054, letter, 0.0009, (0.143, -0.365, 0.18), option)
    for obj, w in [(b_letter, 1.86), (opt_symbol, 2.05), (opt_name, 2.05)]:
        for v in obj.data.vertices:
            x, y = v.co.x + obj.location.x, v.co.y + obj.location.y
            v.co.z += 0.079 * (0.32 * (x / w) ** 2 + 0.85 * (y / 1.86) ** 2)
        obj.data.update()
    # A black mirror underneath the keys, rolled away at the back.
    box(
        "Soundstage",
        (0, 0, -0.919),
        (44, 44, 0.31),
        coat("Rubber", "08090c", 0.43, 0.293, 0.18, 0.17, 0.16),
        0.1,
    )
    lights.append(panel("Switch reflection", (0.4, -2.28, 0.88), (5, 0.48), 5, "ff551d", (0.82, 0.0, -0.11), 9))
    lights.append(panel("Narrow print light", (1.5, 4, 4.1), (4, 2.5), 65, "ffffff", (0.9, 0.0, 0.16), -27))
    lights.append(panel("Blue lip", (-5.8, -1.14, -0.005), (3, 0.35), 35, "b0c4ff", (-0.7, 0, -0.22), -76))
    lights.append(panel("Cap reflection", (3, -2.9, 2.1), (2.4, 0.54), 17, "ffd8c5", (1.2, 0, -0.04), 26))
    lights[1].data.energy = 145
    lights[2].data.energy = 135
    lights[4].data.energy = 35
    lights[5].data.energy = 25


def keys(b, tall):
    press = eased(b, DOWN[0] - 0.239, DOWN[0]) * (1 - eased(b, UP[0] - 0.294, UP[0]))
    click = eased(b, DOWN[1] - 0.217, DOWN[1]) * (1 - eased(b, UP[1] - 0.268, UP[1]))
    # Light comes on at the contact point. The moving cap compresses the
    # spring cover while the rim stays put, so the stroke reads in silhouette.
    for i, (o, x, t) in enumerate([(option, -1.09, press), (bcap, 1.05, click)]):
        hit, release = DOWN[i], UP[i]
        ring = max(0, b - release)
        rebound = 0.021 * sin(26 * ring) * math.exp(-12 * ring)
        o.location = (x, 0, -0.266 * t + rebound)
        o.rotation_euler = (rad(1.1 * pulse(b, hit - 0.075, 0.109)), rad(-0.56 * t), 0)
        keyframe(o, "location", "rotation_euler")
        material = switch_lights[i].node_tree.nodes.get("Principled BSDF")
        guide = material.inputs["Base Color"]
        guide.default_value = tuple(
            mix(u, v, eased(t, 0.42, 0.95))
            for u, v in zip(rgb("342b29"), rgb("ff7432") if i else rgb("ffe3c1"))
        )
        keyframe(guide, "default_value")
        led = material.inputs["Emission Strength"]
        led.default_value = (
            0.018 + (2.4 + 2.19 * i) * eased(t, 0.527, 0.956) + 3.2 * pulse(b, hit + 0.027, 0.131)
        )
        keyframe(led, "default_value")
    # The camera settles before each strike. Follow the type on the next
    # key with focus, never with the vertical position of the camera.
    x = track(
        b,
        (14.47, 1.05),
        (14.99, 1.05),
        (15.658, -0.332),
        (16.17, -0.365),
        (16.797, 0.21),
        (17.178, 0.245),
        (17.67, 0.803),
        (18.014, 1.229),
        (18.385, 1.60),
        (18.779, 1.77),
        (19.31, 1.831),
    )
    if tall:
        x = track(
            b,
            (14.47, 1.05),
            (14.984, 1.05),
            (15.701, -1.04),
            (16.144, -1.065),
            (16.767, 1.013),
            (17.195, 1.053),
            (17.682, 1.084),
            (18.11, 1.27),
            (18.491, 1.65),
            (18.79, 1.77),
            (19.36, 1.83),
        )
    y = track(
        b,
        (14.65, 0),
        (15.72, -0.106),
        (16.19, -0.106),
        (16.746, -0.116),
        (17.225, -0.116),
        (17.676, -0.052),
        (18.22, 0.236),
        (18.91, 0.39),
    )
    z = track(b, (14.967, 0.181), (15.685, -0.088), (17.322, -0.088), (18.26, 0.181))
    width = key_span(b, tall)
    az = rad(
        track(
            b,
            (14.6, 0),
            (14.98, 0),
            (15.685, -21),
            (16.136, -21.5),
            (16.765, 15.5),
            (17.23, 16.28),
            (17.946, 31.4),
            (18.73, 43),
        )
    )
    el = rad(
        track(
            b,
            (14.6, 0),
            (14.98, 0),
            (15.736, -41.6),
            (16.239, -42.23),
            (16.786, -44.55),
            (17.244, -44.225),
            (17.88, -27.77),
            (18.814, -11.13),
        )
    )
    roll = track(
        b,
        (14.65, 0),
        (14.98, 0),
        (15.682, -6.4),
        (16.191, -6.49),
        (16.773, 5.63),
        (17.24, 5.832),
        (18.19, 17.46),
        (18.85, 29),
    )
    lens = track(
        b, (14.89, 67), (15.71, 61), (16.136, 61), (16.468, 56.5), (16.759, 62), (17.28, 62), (18.75, 78)
    ) * (1.15 if tall else 1)
    r = width * lens / 36
    at = Vector((x, y, z))
    pos = at + r * Vector((sin(az) * cos(el), sin(el), cos(az) * cos(el)))
    shift = s(b, 16.123, 16.791)
    focus = Vector((mix(-1.03, 1.05, shift), 0, 0.181 - 0.266 * mix(press, click, shift)))
    aperture = dolly(
        b,
        (14.52, 2.1),
        (15.04, 1.54),
        (15.86, 1.06),
        (16.51, 1.51),
        (17.09, 0.98),
        (17.77, 0.84),
        (18.76, 0.38),
    )
    look(pos, at, lens, roll, aperture)
    cam.data.dof.focus_distance = mix(
        r, (pos - focus).dot((pos - at).normalized()), s(b, 15.16, 15.69) * (1 - s(b, 17.59, 18.06))
    )
    cam.data.dof.focus_distance *= 1 - 0.44 * s(b, 18.166, 18.777)
    expose(cam)
    t = b - 15
    move_light(0, (-3 + t, 4.86, 2.1), (0.2, 0, 0), 12 + 5 * t, 112 + 90 * pulse(b, 16, 0.37))
    move_light(3, (-5 + t * 1.28, -1.7, 5.6), (x, 0, 0), 25, 146 + 52 * pulse(b, 15.94, 0.34))
    move_light(
        6,
        (x, -2.8, 0.52),
        (x, 0, -0.28),
        2,
        6 + 24 * pulse(b, DOWN[0] + 0.01, 0.215) + 21 * pulse(b, DOWN[1] + 0.03, 0.21),
    )
    move_light(7, (-2.2 + t, 4.6, 4.48), (x, 0, 0), -15, 28 + 74 * pulse(b, 16.91, 0.32))
    # The B resolves through the face just as the cap rotates.
    k0 = signal_inlay.node_tree.nodes.get("Principled BSDF")
    k1 = letter.node_tree.nodes.get("Principled BSDF")
    k1.inputs["Emission Strength"].default_value = 0.59 + 1.33 * press
    keyframe(k1.inputs["Emission Strength"], "default_value")
    light = s(b, 14.955, 15.2)
    k0.inputs["Base Color"].default_value = tuple(
        mix(a, z, light) for a, z in zip(rgb("ff4b03"), rgb("fff6e5"))
    )
    k0.inputs["Emission Strength"].default_value = 0.235 + 0.4 * light + 1.46 * click
    keyframe(k0.inputs["Base Color"], "default_value")
    keyframe(k0.inputs["Emission Strength"], "default_value")


def badge_material():
    m = coat("Slate", "485361", 0.52, 0.347, 0.46, 0.23, 0.23, 0.164)
    nodes = m.node_tree.nodes
    link = m.node_tree.links.new
    bs = nodes.get("Principled BSDF")
    coords = nodes.new("ShaderNodeTexCoord")
    split = nodes.new("ShaderNodeSeparateXYZ")
    ramp = nodes.new("ShaderNodeValToRGB")
    ramp.color_ramp.elements[0].color = rgb("272e39")
    ramp.color_ramp.elements[1].color = rgb("748192")
    link(coords.outputs["Generated"], split.inputs[0])
    link(split.outputs["Y"], ramp.inputs[0])
    link(ramp.outputs["Color"], bs.inputs["Base Color"])
    link(ramp.outputs["Color"], bs.inputs["Emission Color"])
    return m


def end_set():
    global deck, app, tiles, inlays, rails, mold
    lineup()
    deck = block("Turntable", None)
    tiles = [hero] + [symbols[x] for x in reversed(WORK)]
    for obj in tiles:
        obj.parent = deck
    for key in set(HIDDEN) - set(WORK):
        symbols[key].hide_render = True
    # Outside face of the last layer. The three bars are proportioned
    # directly from the icon shipped in Rebrab, with a slim nickel lip.
    app = block("Badge", None, deck)
    app.rotation_euler.y = pi
    mold = badge_material()
    solid("squircle", BADGE - 0.017, 0.201, graphite, 0.043, (0, 0, -0.071), app, rim, 14)
    solid("squircle", BADGE - 0.004, 0.024, hot, 0.005, (0, 0, 0.024), app, steps=6)
    solid("squircle", BADGE - 0.026, 0.043, black, 0.012, (0, 0, 0.0555), app, steps=10)
    solid("fascia", BADGE, 0.166, mold, 0.016, (0, 0, 0.117), app, steps=12)
    rails = []
    inlays = []
    for i, width in enumerate([0.625, 0.48, 0.337]):
        glint = coat("Pearl " + str(i + 1), "f6f7fc", 0.39, 0.275, 0.21, 0.19, 0.08, 0.31)
        inlays.append(glint)
        obj = solid(
            "rail" + str(i),
            width * BADGE,
            0.069,
            glint,
            0.016,
            (0, (1 - i) * 0.157 * BADGE, 0.226),
            app,
            rim,
            12,
        )
        rails.append(obj)
    lights.append(panel("Wing", (-3.8, 1.43, -2.9), (0.88, 9.4), 100, "f6f7ff", roll=-33))
    lights.append(panel("Oblique silk", (5, 2.4, 2.9), (13, 0.9), 56, "ff6222", roll=-39))


def finale(b, tall):
    w, h = dims(tall)
    sx, sy, p = return_view(b, tall)
    intro = Vector(((w * 0.5 - sx) * PITCH / p, (sy - h * 0.5) * PITCH / p, 0.122))
    # Keep the cloud on the optical axis while the other components
    # separate. The app face is on the back of the stack, out of view.
    advance = s(b, 32.89, 35.393)
    fan = s(b, 32.33, 33.965)
    # A helix unwinds into the profile's five symbols. Give them a
    # full beat facing the viewer before the turn closes the assembly.
    fan_out = s(b, 33.19, 34.898) * (1 - s(b, 35.61, 36.87))
    space = track(
        b,
        (32.33, 0),
        (33.02, 0.226),
        (33.965, 0.715),
        (34.843, 1.23),
        (35.52, 1.21),
        (36.42, 0.75),
        (37.55, 0.366),
        (39.22, 0.441),
        (40.11, 0.51),
    )
    rotation = track(
        b,
        (33.27, 0),
        (34.91, 3.68),
        (35.769, 7.28),
        (36.44, 24.56),
        (37.48, 84.85),
        (38.39, 133),
        (39.52, 169),
        (40.328, 180),
    )
    deck.rotation_euler = (
        rad(track(b, (33.15, 0), (35.6, 6.6), (36.635, 4), (38.07, -13), (39.45, -5), (40.32, 0))),
        rad(rotation),
        rad(track(b, (32.7, 0), (34.22, 9.2), (36.22, -8), (37.264, -6), (38.11, 12), (39.81, 2), (40.32, 0))),
    )
    keyframe(deck, "rotation_euler")
    for j, obj in enumerate(tiles):
        slide = s(b, 33.262 + 0.028 * j, 34.934 + 0.07 * j)
        orbit = sin(pi * slide)
        bend = s(b, 32.36 + 0.056 * j, 33.7 + 0.056 * j) * (1 - s(b, 34.32, 35.07 + 0.096 * j))
        obj.location = (
            mix(-j * PITCH, (2.66 - j) * 0.991 * fan_out, slide),
            (
                0.126 * (2.6 - j) * orbit
                + 0.18 * sin(pi * j / 2) * bend
                + 0.169 * sin(pi * (j * 0.65 - 0.6)) * fan_out
            ),
            (3 - j) * space,
        )
        turn = rad(-39 * fan_out + (4 - 1.3 * j) * bend)
        clock = rad((-3 + 1.95 * j) * orbit + (51.6 if tall else 1.08) * fan_out)
        obj.rotation_euler = (
            Matrix.Rotation(turn, 3, "Y")
            @ Matrix.Rotation(clock, 3, "Z")
            @ Matrix.Rotation(rad(-4.8 * sin(2.2 * j) * bend), 3, "X")
        ).to_euler("XYZ")
        keyframe(obj, "location", "rotation_euler")
    # End of the visible row exits the field before the returning sweep.
    for j, key in enumerate(SYSTEM):
        o = symbols[key]
        o.location = ((j + 1) * PITCH + 31 * s(b, 32.09, 34.37), 0.095 * j * fan, 0)
        keyframe(o, "location")
    app.location = (
        mix(-11.37, -3.39 * fan_out, s(b, 33.444, 35.44)),
        0.09 * sin(advance * pi),
        -3 * space - 0.037,
    )
    keyframe(app, "location")
    for j, obj in enumerate(rails):
        hit = RAILS[j]
        reveal = s(b, hit - 0.333, hit + 0.063)
        obj.location.z = mix(0.106, 0.209, reveal) + 0.005 * pulse(b, hit + 0.044, 0.115)
        obj.rotation_euler.y = rad(-1.34 * (1 - reveal))
        keyframe(obj, "location", "rotation_euler")
        # The rails start below the fascia in shadow. Catch the light as
        # they pass the lip, each landing on its own sixteenth note.
        ink = inlays[j].node_tree.nodes.get("Principled BSDF").inputs
        shine = s(b, hit - 0.15, hit + 0.097)
        for slot in ["Base Color", "Emission Color"]:
            ink[slot].default_value = tuple(mix(u, v, shine) for u, v in zip(rgb("28313e"), rgb("f6f7fc")))
            keyframe(ink[slot], "default_value")
        ink["Emission Strength"].default_value = 0.31 * shine + 0.21 * pulse(b, hit + 0.042, 0.125)
        keyframe(ink["Emission Strength"], "default_value")
    # Frame the face as the carriage rotates behind it.
    basis = deck.rotation_euler.to_matrix()
    mark = basis @ (app.location + Vector((0, 0, -0.201)))
    cloud = basis @ (tiles[1].location + Vector((0, 0, 0.115)))
    lock_x, lock_y, size = lockup(b, tall)
    # An off-axis lens shift keeps the hidden layers behind the badge
    # while making room for the title. The camera stays square to its face.
    fixed = mark + Vector((0, 0, 0.008))
    cam.data.shift_x = (w * 0.5 - lock_x) / w
    cam.data.shift_y = (lock_y - h * 0.5) / w
    keyframe(cam.data, "shift_x", "shift_y")
    target = Vector(intro).lerp(cloud, s(b, 32.07, 33.31))
    target = target.lerp(Vector((-0.354 * fan_out, -0.019, 0.164 * fan_out)), s(b, 33.28, 34.93))
    target = target.lerp(mark, s(b, 36.654, 38.38))
    target = target.lerp(fixed, s(b, 39.12, 40.275))
    az = rad(
        track(
            b,
            (32.09, 0),
            (32.59, -9),
            (33.307, -30.5),
            (34.348, -37.3),
            (35.54, -43.3),
            (35.96, -50.9),
            (36.26, -57),
            (37.46, -48),
            (38.47, -18),
            (39.14, -8),
            (40.32, 0),
        )
    )
    el = rad(
        track(
            b,
            (32.09, 0),
            (33.24, 10.2),
            (34.367, 13.2),
            (35.689, 7),
            (36.313, 6.31),
            (37.76, -13),
            (38.787, -8.1),
            (39.6, 6.6),
            (40.32, 0),
        )
    )
    roll = track(
        b,
        (32.09, 0),
        (33.722, -8.12),
        (34.89, -1.6),
        (36.07, 14.72),
        (37.28, 14.35),
        (38.53, -14.4),
        (39.39, -5.1),
        (40.331, 0),
    )
    if tall:
        roll += track(b, (33.58, 0), (34.525, 47), (35.16, 57.8), (35.661, 55), (37.827, 0))
    lens = track(b, (31.87, 63), (33.28, 55), (36, 65), (37.65, 48), (39.3, 61), (40.31, 69)) * (
        1.144 if tall else 1
    )
    zoom = dolly(
        b,
        (32.47, 4.78),
        (33.33, 2.48),
        (34, 4.92),
        (34.759, 11.48),
        (35.38, 12.35),
        (36.07, 10.36),
        (36.99, 5.855),
        (37.519, 4.36),
        (38.13, 3.14),
        (38.889, 1.66),
        (39.301, 1.59),
        (39.72, 2.325),
        (40.25, 5.05),
    )
    if tall:
        zoom *= track(
            b,
            (32.32, 0.668),
            (33.56, 0.697),
            (34.956, 0.637),
            (35.79, 0.633),
            (36.739, 0.824),
            (38.43, 0.825),
            (39.39, 0.758),
            (39.89, 0.585),
        )
    width = mix(w * PITCH / p, zoom, s(b, 32.144, 33.265))
    width = mix(width, w * BADGE / size, s(b, 39.75, 40.291))
    aperture = dolly(
        b,
        (32.09, 9),
        (32.98, 1.011),
        (33.75, 0.74),
        (35.06, 2.19),
        (36.34, 1.86),
        (37.36, 1.61),
        (38.42, 0.908),
        (39.16, 1.02),
        (40.1, 4.62),
        (40.39, 9.4),
    )
    r = width * lens / 36
    pos = target + r * Vector((sin(az) * cos(el), sin(el), cos(az) * cos(el)))
    look(pos, target, lens, roll, aperture)
    expose(cam)
    # Moving softboxes etch the stack and sweep the badge as its rails surface.
    start = s(b, 31.771, 33.056)
    refocus = s(b, 37.631, 39.56)
    travel = track(
        b,
        (31, -4.16),
        (32.83, -2.72),
        (33.42, 0.38),
        (35.16, 1.36),
        (36.489, 3.65),
        (38.01, 5.4),
        (39.43, 4.1),
        (40.64, 1.75),
        (42.049, -2.785),
        (43.866, -3.5),
        (44.73, -3.919),
    )
    move_light(0, (0.7, 3.98, 3.1), (0, 0, 0), 14, mix(293, 185, refocus))
    move_light(1, (4.8, 1.75, -1.6), (0, 0, 0), 44, mix(465, 188, refocus))
    move_light(2, (-5.6, -0.76, 1.61), (0, 0, 0), 82, mix(193, 104, refocus))
    move_light(3, (0.45 * travel - 2.85, -2.58, 5.65), (0, 0, 0), 33, mix(268, 112, refocus))
    move_light(4, (3, -3.6, -1.49), (0, 0, 0), -13, 175 + 143 * pulse(b, 36, 0.87))
    move_light(5, (1.11 + travel, 1.5, 5.6), (0, 0, 0), 54, mix(72, 49, refocus))
    move_light(
        6,
        (2.18 * travel, 1.175, 4.99),
        (0, 0, 0),
        26,
        45 + 183 * pulse(b, 33.33, 0.81) + 114 * pulse(b, 40, 1.04),
    )
    move_light(7, (0, 0.1, 8.4), (0, 0, 0), 0, 1 + 4239 * (1 - start) + 419 * refocus)
    move_light(8, (-3.5, 2.18, -3.14), (0.0, 0, 0), -51, 156 * start + 146 * pulse(b, 36.01, 0.79))
    move_light(9, (4.08, 1.64, 2.87), (0, 0, 0), -39, 43 + 115 * pulse(b, 37.45, 0.81))


def render(dest):
    temporary = dest.with_suffix(".part.png")
    sc.render.filepath = str(temporary)
    start = time.time()
    if "FINISHED" not in bpy.ops.render.render(write_still=True):
        raise RuntimeError("Render cancelled")
    temporary.replace(dest)
    print("DONE", dest.name, round(time.time() - start, 2), flush=True)


def cli():
    p = argparse.ArgumentParser()
    p.add_argument("dest", type=Path)
    p.add_argument("--width", type=int, default=1024, help="Long side in pixels")
    p.add_argument("--samples", type=int, default=16)
    p.add_argument("--cpu", action="store_true")
    p.add_argument("--tall", action="store_true")
    p.add_argument("--scene", default="opening", choices=("opening", "keys", "finale"))
    p.add_argument("--save-only", action="store_true", help="Write the animated Blender set without rendering")
    p.add_argument("--beats")
    p.add_argument("--frames")
    p.add_argument("--take", default="plates")
    p.add_argument("--shutter", type=float, default=0.43)
    p.add_argument("--resume", action="store_true")
    return p.parse_args(sys.argv[sys.argv.index("--") + 1 :])


def export_set(directory, name):
    path = directory.parent / (name + ".blend")
    if path.exists():
        raise FileExistsError(path.name)
    # A self-contained Blender project in camera view, with relative outputs.
    # The viewport color approximates the base coat in the solid preview.
    for mat in bpy.data.materials:
        if not mat.node_tree:
            continue
        coat = mat.node_tree.nodes.get("Principled BSDF")
        if coat:
            mat.diffuse_color = coat.inputs["Base Color"].default_value
    for screen in bpy.data.screens:
        for area in screen.areas:
            for space in area.spaces:
                if space.type == "FILE_BROWSER" and space.params:
                    space.params.directory = b"/" * 1023
                    space.params.directory = b"//"
                elif space.type == "VIEW_3D" and space.region_3d:
                    space.region_3d.view_perspective = "CAMERA"
                    space.overlay.show_overlays = False
                    space.shading.color_type = "MATERIAL"
                    space.shading.type = "SOLID"
    sc.render.filepath = "//Frames/" + name + "/####"
    sc.frame_set(frame_no({"opening": 1.58, "keys": 16.48, "finale": 37.72}[name]))
    if "FINISHED" not in bpy.ops.wm.save_as_mainfile(filepath=str(path), compress=True, relative_remap=False):
        raise RuntimeError("Could not save the set")
    print("SAVED", path.name, sc.frame_start, sc.frame_end, flush=True)


def run(a):
    global k
    studio(a)
    materials()
    build, action = {
        "opening": (lineup, opening),
        "finale": (end_set, finale),
        "keys": (keyboard, keys),
    }[a.scene]
    frames = PLATES[a.scene]
    start, stop = frames[0], frames[-1]
    if a.beats:
        frames = sorted({frame_no(float(b)) for b in a.beats.split(",")})
    if a.frames:
        part = [int(i) for i in a.frames.split(":")]
        frames = range(*part) if len(part) > 1 else part
    if not frames or min(frames) < start or max(frames) > stop:
        raise ValueError("Frame outside requested shot")
    build()
    sc.render.use_motion_blur = a.shutter > 0
    sc.render.motion_blur_shutter = max(0.01, a.shutter)
    sc.render.motion_blur_position = "CENTER"
    sc.frame_start = start
    sc.frame_end = stop
    for k in range(start - 2, stop + 3):
        action(music(k), a.tall)
    directory = a.dest / a.take / ("vertical" if a.tall else "wide") / a.scene
    directory.mkdir(exist_ok=True, parents=True)
    if a.save_only:
        export_set(directory, a.scene)
        return
    for n in frames:
        path = directory / f"{n:04d}.png"
        if a.resume and path.is_file():
            continue
        sc.frame_set(n)
        render(path)


if __name__ == "__main__":
    run(cli())
