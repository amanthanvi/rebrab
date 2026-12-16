#!/usr/bin/env python3
"""Check the decoded picture, AAC timing and audio level of an exported film.

Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import argparse
import json
import struct
import subprocess
from fractions import Fraction
from hashlib import sha256
from itertools import pairwise
from pathlib import Path

import numpy as np
from encode import FFMPEG
from foley import measure, read
from scipy import signal
from timing import FPS, FRAMES, RATE, SAMPLES


def require(ok, message):
    if not ok:
        raise ValueError(message)


def fast_start(movie):
    """A network player must be able to read the metadata before the first frame."""
    with movie.open("rb") as stream:
        end = movie.stat().st_size
        while stream.tell() + 8 <= end:
            offset = stream.tell()
            size, kind = struct.unpack(">I4s", stream.read(8))
            if size == 1:
                size = struct.unpack(">Q", stream.read(8))[0]
            require(size >= stream.tell() - offset and offset + size <= end, "Invalid MP4 box")
            if kind in (b"moov", b"mdat"):
                return kind == b"moov"
            stream.seek(offset + size)
    return False


def video_sha256(movie):
    return (
        subprocess.check_output(
            [*FFMPEG, "-i", str(movie), "-map", "0:v:0", "-c:v", "copy", "-f", "hash", "-hash", "sha256", "-"]
        )
        .decode()
        .strip()
        .split("=")[1]
    )


def media_streams(movie):
    return json.loads(
        subprocess.check_output(
            ["ffprobe", "-v", "error", "-show_streams", "-print_format", "json", str(movie)]
        )
    )["streams"]


def decoded_audio(movie):
    data = subprocess.check_output([*FFMPEG, "-i", str(movie), "-map", "0:a:0", "-f", "f32le", "-"])
    # Raw AAC decoding can include the zero padding from its last 1024-sample block.
    output = np.frombuffer(data, dtype="<f4").reshape(-1, 2)[:SAMPLES].astype(float)
    require(output.shape == (SAMPLES, 2) and np.isfinite(output).all(), "Incomplete audio")
    return output


def inspect(movie, master, width, height, silent=None):
    require(fast_start(movie), "Place MP4 metadata before the media data")
    streams = media_streams(movie)
    require(len(streams) == 2, "Expected one video stream and one audio stream")
    video, audio = streams
    require(video["codec_name"] == "h264" and video["pix_fmt"] == "yuv420p", "Use H.264 4:2:0")
    require((video["width"], video["height"]) == (width, height), "Unexpected dimensions")
    require(
        all(video.get(k) == "bt709" for k in ["color_space", "color_primaries", "color_transfer"])
        and video["color_range"] == "tv",
        "Expected limited range Rec. 709",
    )
    require(
        int(video["nb_frames"]) == FRAMES and Fraction(video["avg_frame_rate"]) == FPS,
        "Incorrect frame rate or duration",
    )
    require(
        audio["codec_name"] == "aac" and int(audio["sample_rate"]) == RATE and audio["channels"] == 2,
        "Expected 48 kHz stereo AAC",
    )
    for stream in streams:
        require(
            int(stream["start_pts"]) == 0
            and int(stream["duration_ts"]) * Fraction(stream["time_base"]) == Fraction(FRAMES, FPS),
            "Track does not span the whole timeline",
        )
    # Decode every frame and check presentation times in presentation order.
    pts = subprocess.check_output(
        [
            "ffprobe",
            "-v",
            "error",
            "-select_streams",
            "v:0",
            "-show_entries",
            "frame=pts,key_frame",
            "-of",
            "json",
            str(movie),
        ]
    )
    frames = json.loads(pts)["frames"]
    unit = Fraction(video["time_base"])
    require(
        len(frames) == FRAMES and all(int(f["pts"]) * unit == Fraction(i, FPS) for i, f in enumerate(frames)),
        "A frame is missing, repeated or mistimed",
    )
    keys = [i for i, frame in enumerate(frames) if frame["key_frame"]]
    require(keys and keys[0] == 0, "The first frame must be independently decodable")
    longest = max(end - start for start, end in pairwise([*keys, FRAMES]))
    require(longest <= FPS, "Allow seeking at least once per second")
    digest = video_sha256(movie)
    if silent:
        require([s["codec_type"] for s in media_streams(silent)] == ["video"], "Use a silent picture track")
        require(digest == video_sha256(silent), "The encoded video changed during muxing")
    output = decoded_audio(movie)
    source = read(master)
    scores = []
    for left, right in zip(output.T, source.T):
        lag = int(np.argmax(signal.correlate(left, right, method="fft"))) - len(right) + 1
        corr = float(np.corrcoef(left, right)[0, 1])
        require(lag == 0 and corr > 0.995, "Audio offset or wrong mix")
        scores.append(round(corr, 7))
    levels = measure(output)
    require(-15 <= levels["lufs"] <= -13 and levels["true_peak_db"] <= -1, "Mix outside loudness limits")
    require(abs(output[-240:]).max() < 0.001, "Unfinished audio tail")
    return {
        "file": movie.name,
        "bytes": movie.stat().st_size,
        "sha256": sha256(movie.read_bytes()).hexdigest(),
        "video_sha256": digest,
        "width": width,
        "height": height,
        "fps": FPS,
        "frames": len(frames),
        "max_keyframe_interval": longest,
        "samples": SAMPLES,
        "lag_samples": 0,
        "correlation": scores,
        "decoded": levels,
    }


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("movie", type=Path)
    cli.add_argument("mix", type=Path)
    cli.add_argument("--size", nargs=2, type=int, default=(1920, 1080))
    cli.add_argument("--picture", type=Path)
    args = cli.parse_args()
    print(json.dumps(inspect(args.movie, args.mix, *args.size, args.picture), indent=2))


if __name__ == "__main__":
    main()
