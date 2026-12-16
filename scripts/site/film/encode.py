"""Encode the film from opaque RGB frames. All the edit masters share one time base.

Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import subprocess
import tempfile
from pathlib import Path

from timing import FPS, FRAMES, RATE

FFMPEG = ["ffmpeg", "-nostdin", "-v", "error", "-xerror"]
WEB_LIMIT = 12_000_000
WEB_RATE = "3660k"


def render_stream(args, dest):
    # Never leave a partial file with the name of a finished export.
    dest.parent.mkdir(exist_ok=True, parents=True)
    partial = dest.with_suffix(".part.mp4")
    subprocess.run(
        [
            *FFMPEG,
            "-y",
            *args,
            "-map_metadata",
            "-1",
            "-map_chapters",
            "-1",
            "-video_track_timescale",
            "60000",
            "-movflags",
            "+faststart+write_colr",
            str(partial),
        ],
        check=True,
    )
    partial.replace(dest)


def picture(folder, dest, width, height, web=False):
    """Make an H.264 video track once. A different mix needs no picture re-encode."""
    for i in range(FRAMES):
        if not (folder / f"{i:04d}.png").is_file():
            raise ValueError(f"Missing picture {i}")
    # RGB PNG frames use full range. Set matrix and range in the conversion
    # as well as in the bitstream and MP4 tags. Lanczos handles the 4K reduction.
    resize = (
        f"scale={width}:{height}:flags=lanczos+accurate_rnd+full_chroma_int:"
        "in_range=full:out_range=tv:out_color_matrix=bt709,format=yuv420p,setsar=1,"
        "setparams=range=limited:color_primaries=bt709:color_trc=bt709:colorspace=bt709"
    )
    args = [
        "-framerate",
        str(FPS),
        "-start_number",
        "0",
        "-threads",
        "5",
        "-i",
        str(folder / "%04d.png"),
        "-map",
        "0:v",
        "-an",
        "-vf",
        resize,
        "-frames:v",
        str(FRAMES),
        "-c:v",
        "libx264",
        "-preset",
        "slow",
        "-profile:v",
        "high",
        "-level:v",
        "5.2" if width > 1920 else "4.2",
        "-g",
        str(FPS),
        "-bf",
        "3",
        "-refs",
        "4",
        "-threads",
        "8",
        "-x264-params",
        "aq-mode=3:aq-strength=0.82:rc-lookahead=60",
        "-colorspace",
        "bt709",
        "-color_primaries",
        "bt709",
        "-color_trc",
        "bt709",
        "-color_range",
        "tv",
    ]
    if web:
        if {width, height} != {1920, 1080}:
            raise ValueError("Use HD dimensions for the website")
        with tempfile.TemporaryDirectory(prefix="rebrab-passes-") as tmp:
            args.extend(["-b:v", WEB_RATE, "-passlogfile", str(Path(tmp) / "rate")])
            subprocess.run([*FFMPEG, *args, "-pass", "1", "-f", "null", "-"], check=True)
            render_stream([*args, "-pass", "2"], dest)
    else:
        render_stream([*args, "-crf", "13"], dest)


def mix(video, pcm, dest, web=False):
    inputs = ["-i", str(video), "-i", str(pcm), "-map", "0:v:0", "-map", "1:a:0"]
    streams = ["-c:v", "copy", "-c:a", "aac", "-b:a", "256k" if web else "320k", "-ar", str(RATE), "-ac", "2"]
    # Let dense beats borrow bits from the tail. Preserve the short stereo
    # switch and rail sounds without substituting noise or channel intensity.
    options = subprocess.check_output([*FFMPEG, "-h", "encoder=aac"])
    if b"-aac_rc " in options:
        streams.extend(["-aac_coder", "nmr", "-aac_rc", "abr", "-aac_pns", "0", "-aac_is", "0"])
    render_stream([*inputs, *streams], dest)
    if web and dest.stat().st_size > WEB_LIMIT:
        raise ValueError("The web export exceeds its 12 MB budget")
