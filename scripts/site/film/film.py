#!/usr/bin/env python3
"""Build the Rebrab film, its original score and two independent camera layouts.

Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import argparse
import csv
import fcntl
import json
import os
import platform
import shutil
import subprocess
import sys
from hashlib import sha256
from importlib.metadata import version
from pathlib import Path

import ember
import encode
import foley
import picture
import shapes
import verify
from PIL import Image
from timing import DOWN, FPS, FRAMES, LEAD, PLATES, RAILS, RATE, SITE, STEP, frame_no

SOURCE = Path(__file__).resolve().parent
MAC_BLENDER = Path("/Applications/Blender.app/Contents/MacOS/Blender")
CAMERAS = {"wide": False, "vertical": True}
CUES = {
    0: "Headphones",
    1: "Cloud",
    2: "Rebrab",
    4: "Menu bar",
    6: "Hide",
    8: "Make",
    9: "room.",
    12: "Reveal",
    14: "Close",
    15: "Keyboard",
    DOWN[0]: "Option",
    DOWN[1]: "B",
    18: "Push in",
    20: "Pointer",
    22: "Search",
    24: "W",
    24.5: "O",
    25: "R",
    25.5: "K",
    27.5: "Return",
    28: "Work",
    32: "Back to metal",
    36: "Fold",
    RAILS[0]: "Top rail",
    RAILS[1]: "Middle rail",
    RAILS[2]: "Bottom rail",
    40: "Badge",
    42: "Wordmark",
    44: "Final chord",
}


def sound(job):
    # Synthesis starts in a fresh process so the seeded instruments and delay lines reset.
    score = job / "Score"
    subprocess.run([sys.executable, "-B", SOURCE / "liquid_temper.py", "--out", score], check=True)
    instruments = sorted((score / "stems").glob("*.wav"))
    if len(instruments) != 9:
        raise ValueError("Expected nine original instruments")
    foley.master(foley.read(score / "Liquid Temper.wav"), foley.Sounds().design(), job / "Sound", instruments)
    with (job / "Cues.csv").open("w", newline="", encoding="utf-8") as stream:
        rows = csv.writer(stream)
        rows.writerow(("cue", "beat", "sample", "seconds", "frame_60fps"))
        for beat, label in CUES.items():
            sample = foley.onset(beat)
            rows.writerow((label, beat, sample, f"{sample / RATE:.7f}", frame_no(beat)))


def dimensions(layout, draft):
    width = 640 if draft else 1920 if CAMERAS[layout] else 3840
    height = width * 9 // 16
    return (height, width) if CAMERAS[layout] else (width, height)


def settings(args):
    requirements = SOURCE / "requirements.txt"
    # Editing a test should not invalidate hours of finished Blender frames.
    sources = sorted(p for p in SOURCE.glob("*.py") if not p.name.startswith("test_"))
    files = [*sources, requirements, SITE / "geist-latin.woff2", SITE / "index.html"]
    packages = [
        line.split("==")[0].split("[")[0]
        for line in requirements.read_text().splitlines()
        if "==" in line and not line.startswith("#")
    ]
    return {
        "source": {p.name: sha256(p.read_bytes()).hexdigest() for p in files},
        "packages": {name: version(name) for name in packages},
        "python": platform.python_version(),
        "draft": args.draft,
        "cpu": args.cpu,
        "samples": 2 if args.draft else 96,
        "frame_rate": FPS,
        "samples_per_beat": STEP,
        "lead": LEAD,
        "frames": FRAMES,
    }


def prepare(job, args):
    manifest = job / "Build.json"
    current = settings(args)
    if manifest.exists():
        if not args.resume:
            raise ValueError("Output exists. Choose a new folder or use --resume.")
        if any(p.is_symlink() for p in job.rglob("*")):
            raise ValueError("Cannot resume a build containing symbolic links")
        if json.loads(manifest.read_text()) != current:
            raise ValueError("Render sources or settings changed. Start a new build in a fresh folder.")
    else:
        if any(job.iterdir()):
            raise ValueError("Choose an empty output folder for a new build")
        manifest.write_text(json.dumps(current, indent=2) + "\n")
    if args.target != "sound":
        renderer = job / "Renderer.txt"
        blender = subprocess.check_output([args.blender, "--version"], text=True).splitlines()[0]
        if renderer.exists() and renderer.read_text().strip() != blender:
            raise ValueError("Blender changed. Use the same renderer to finish this build.")
        renderer.write_text(blender + "\n")
    return current


def check_image(file, size, mode, frame=None, samples=None):
    # Images are renamed into place only after writing. Refuse stale or corrupt
    # frames on resume so even an interrupted job cannot mix different takes.
    with Image.open(file) as image:
        if image.size != size or image.mode != mode or image.format != "PNG":
            raise ValueError(f"Wrong frame format in {file.name}")
        if frame is not None and (
            int(image.info.get("Frame", -1)) != frame
            or int(image.info.get("cycles.ViewLayer.samples", -1)) != samples
        ):
            raise ValueError(f"Wrong Blender frame or sample count in {file.name}")
        image.verify()


def studio(job, layout, size, samples, args):
    command = [
        args.blender,
        "--background",
        "--factory-startup",
        "--disable-autoexec",
        "-noaudio",
        "--threads",
        str(args.workers),
        "--python-exit-code",
        "1",
        "--python",
        SOURCE / "studio.py",
        "--",
        job,
        "--width",
        str(max(size)),
        "--samples",
        str(samples),
    ]
    if args.cpu:
        command.append("--cpu")
    if CAMERAS[layout]:
        command.append("--tall")
    for shot, frames in PLATES.items():
        # Retain animated Blender scenes as well as their rendered RGBA plates.
        scene = job / "Studio" / layout / (shot + ".blend")
        base = [*command, "--scene", shot]
        if not scene.exists():
            subprocess.run([*base, "--take", "Studio", "--save-only"], check=True)
        if args.target == "sets":
            continue
        folder = job / "Cache" / "plates" / layout / shot
        paths = {frame: folder / f"{frame:04d}.png" for frame in frames}
        if any(not file.exists() for file in paths.values()):
            subprocess.run([*base, "--take", "Cache/plates", "--resume"], check=True)
        for frame, file in paths.items():
            check_image(file, size, "RGBA", frame, samples)
        print(f"Verified {len(paths)} plates for {layout} {shot}", flush=True)


def composite(job, layout, size, args):
    frames = job / "Cache" / "frames" / layout
    todo = [i for i in range(FRAMES) if not (frames / f"{i:04d}.png").exists()]
    picture.compose(
        job,
        frames,
        CAMERAS[layout],
        max(size),
        job / "Cache" / "plates",
        todo,
        args.workers,
        instant=args.draft,
    )
    for i in range(FRAMES):
        check_image(frames / f"{i:04d}.png", size, "RGB")
    return frames


def export(job, frames, layout, draft=False):
    size = dimensions(layout, draft)
    if draft:
        outputs = [(f"Draft-{layout}.mp4", size, False)]
    elif CAMERAS[layout]:
        outputs = [("Rebrab-Portrait.mp4", size, False), ("rebrab-portrait.mp4", size, True)]
    else:
        outputs = [
            ("Rebrab-4K.mp4", size, False),
            ("Rebrab-1080p.mp4", (1920, 1080), False),
            ("rebrab.mp4", (1920, 1080), True),
        ]
    mix = job / "Sound" / "Mix.wav"
    checks = []
    for name, (w, h), web in outputs:
        print(f"Encoding {name}", flush=True)
        picture_track = job / ("Cache/web" if web else "Picture") / name
        movie = job / "Site" / name if web else job / name
        encode.picture(frames, picture_track, w, h, web)
        encode.mix(picture_track, mix, movie, web)
        checks.append(verify.inspect(movie, mix, w, h, picture_track))
    (job / f"Verification-{layout}.json").write_text(json.dumps(checks, indent=2) + "\n")
    return checks


def build(job, args):
    config = prepare(job, args)
    if args.target != "sets":
        sound(job)
    if args.target == "sound":
        return
    shapes.build(job / "shapes.json")
    if args.target == "all":
        ember.make(1280 if args.draft else 6144, job / "ember.png")
    for layout in CAMERAS if args.layout == "both" else [args.layout]:
        size = dimensions(layout, args.draft)
        studio(job, layout, size, config["samples"], args)
        if args.target == "all":
            export(job, composite(job, layout, size, args), layout, args.draft)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="New build directory outside the published site")
    parser.add_argument("--layout", choices=[*CAMERAS, "both"], default="both")
    parser.add_argument("--draft", action="store_true", help="640-pixel proof, two samples and no web exports")
    parser.add_argument(
        "--cpu",
        action="store_true",
        default=sys.platform != "darwin",
        help="Use the CPU instead of Metal on macOS",
    )
    parser.add_argument("--workers", type=int, default=4, help="Blender threads and compositor processes")
    parser.add_argument("--target", choices=["sound", "sets", "all"], default="all")
    parser.add_argument("--blender", default=shutil.which("blender") or MAC_BLENDER)
    parser.add_argument("--resume", action="store_true", help="Reuse completed frames from the same build")
    args = parser.parse_args()
    if not __debug__:
        parser.error("Run without Python optimization to keep audio checks enabled")
    if args.workers < 1:
        parser.error("Choose at least one worker")
    if args.target != "sound" and not shutil.which(args.blender):
        parser.error("Install Blender or pass the executable path with --blender")
    if args.target != "sets" and (not shutil.which("ffmpeg") or not shutil.which("ffprobe")):
        parser.error("Install FFmpeg with ffprobe and libx264")
    job = args.output.resolve()
    if job.is_relative_to(SITE) or job.is_relative_to(SOURCE):
        parser.error("Use a build folder outside the site and film sources")
    job.mkdir(parents=True, exist_ok=True)
    # Prevent separate invocations from writing into the same production cache.
    directory = os.open(job, os.O_RDONLY)
    try:
        try:
            fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            parser.error("Another process is using this film directory")
        build(job, args)
    finally:
        os.close(directory)


if __name__ == "__main__":
    main()
