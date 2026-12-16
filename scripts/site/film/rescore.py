#!/usr/bin/env python3
"""Lay a prepared stereo cue and the original effects against a set of silent picture masters.

Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import argparse
import json
from pathlib import Path

import encode
import foley
import verify

OUTPUTS = {
    "Rebrab-4K.mp4": (3840, 2160),
    "Rebrab-1080p.mp4": (1920, 1080),
    "Rebrab-Portrait.mp4": (1080, 1920),
}


def rescore(picture, cue, output):
    if not __debug__:
        raise ValueError("Run without Python optimization so the audio assertions are active")
    for name in OUTPUTS:
        if not (picture / name).is_file():
            raise ValueError(f"Missing picture master {name}")
    music = foley.read_cue(cue)
    if not music.any():
        raise ValueError("The cue is silent")
    if abs(music[-240:]).max() > 0.0008:
        raise ValueError("Let the cue decay to silence before its end")
    output.mkdir(parents=True, exist_ok=False)
    folder = output / "Sound"
    foley.master(foley.align(music), foley.Sounds().design(), folder)
    mix = folder / "Mix.wav"
    results = []
    for name, size in OUTPUTS.items():
        source = picture / name
        final = output / name
        encode.mix(source, mix, final)
        results.append(verify.inspect(final, mix, *size, source))
        print("Verified", name)
    (output / "Verification.json").write_text(json.dumps(results, indent=2) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("picture", type=Path, help="Picture folder containing three silent masters")
    parser.add_argument("cue", type=Path, help="Prepared 48 kHz stereo WAV")
    parser.add_argument("output", type=Path, help="New folder for the mix and all three films")
    args = parser.parse_args()
    rescore(args.picture, args.cue, args.output)
