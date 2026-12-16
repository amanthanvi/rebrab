"""Build a portable Blender 5.3 video editing project from a completed film directory.

Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import csv
import os
import sys
import wave
from pathlib import Path

import bpy

FPS = 60
RATE = 48_000
SAMPLES = 1_130_400
FRAMES = SAMPLES * FPS // RATE
SIZES = {"1080p": (1920, 1080), "4K": (3840, 2160), "Portrait": (1080, 1920)}
EFFECTS = ("Air", "Contact", "Metal")
# Small labels keep the overview readable. Every event is in Cues.csv.
MARKERS = {
    "Headphones": "Start",
    "Menu bar": "Menu",
    "Hide": "Hide",
    "Make": "Make room",
    "Reveal": "Bar",
    "Close": "Close",
    "Option": "Opt",
    "B": "B",
    "Pointer": "Pointer",
    "Search": "Search",
    "W": "Type",
    "Work": "Work",
    "Back to metal": "Metal",
    "Fold": "Fold",
    "Top rail": "Rails",
    "Badge": "Icon",
    "Wordmark": "Type on",
    "Final chord": "Chord",
}


def set_format(scene, size, output):
    scene.use_fake_user = True
    scene.frame_start = 0
    scene.frame_end = FRAMES - 1
    scene.sync_mode = "AUDIO_SYNC"
    scene.frame_set(0)
    scene.display_settings.display_device = "sRGB"
    scene.view_settings.view_transform = "Standard"
    scene.view_settings.look = "None"
    scene.sequencer_colorspace_settings.name = "sRGB"
    render = scene.render
    render.use_sequencer = True
    render.use_compositing = False
    render.resolution_x, render.resolution_y = SIZES[size]
    render.resolution_percentage = 100
    render.fps, render.fps_base = FPS, 1
    render.use_file_extension = True
    render.image_settings.media_type = "VIDEO"
    render.image_settings.file_format = "FFMPEG"
    fmt = render.ffmpeg
    fmt.format = "MPEG4"
    fmt.codec = "H264"
    fmt.constant_rate_factor = "CUSTOM"
    fmt.custom_constant_rate_factor = 15
    fmt.audio_codec = "AAC"
    fmt.audio_bitrate = 320
    fmt.audio_mixrate = RATE
    fmt.audio_channels = "STEREO"
    fmt.gopsize = FPS
    fmt.ffmpeg_preset = "GOOD"
    render.filepath = "//Exports/Rebrab-" + output + ".mp4"


def add_sound(sequence, path, channel):
    with wave.open(str(path), "rb") as audio:
        if (audio.getframerate(), audio.getnframes(), audio.getnchannels()) != (RATE, SAMPLES, 2):
            raise ValueError(f"Check the sound format of {path.name}")
    strip = sequence.strips.new_sound(path.stem, path.as_posix(), channel, 0)
    strip.sound.filepath = "//" + path.as_posix()
    strip.show_waveform = True
    strip.color_tag = "COLOR_03" if path.stem in EFFECTS else "COLOR_04"
    strip.volume = 1
    strip.select = channel == 1
    if abs(strip.right_handle - FRAMES) > 1:
        raise ValueError("Check audio duration")
    strip.right_handle = FRAMES
    sequence.channels[channel].name = path.stem
    return strip


def prepare(scene, size, cues, instruments=()):
    set_format(scene, size, "Instruments" if instruments else size)
    sequence = scene.sequence_editor_create()
    music = list(instruments) or [Path("Sound/Music.wav")]
    tracks = music + [Path("Sound") / (name + ".wav") for name in EFFECTS]
    channels = [add_sound(sequence, path, i) for i, path in enumerate(tracks, 1)]
    source = "Picture/Rebrab-" + size + ".mp4"
    channel = len(tracks) + 1
    picture = sequence.strips.new_movie("Picture  /  " + size, source, channel, 0)
    if picture.right_handle != FRAMES or abs(picture.fps - FPS) > 0.0001:
        raise ValueError("Wrong picture rate or duration")
    picture.filepath = "//" + source
    picture.color_tag = "COLOR_05"
    picture.select = False
    picture.lock = True
    sequence.channels[channel].name = "Picture"
    sequence.active_strip = channels[0]
    for name, label in MARKERS.items():
        scene.timeline_markers.new(label, frame=cues[name])
    print("Prepared", scene.name, FRAMES, "frames and", len(tracks), "audio strips")


def layout():
    # The template retains the previous directory beyond the end of the
    # replacement string. Clear that storage before using relative paths.
    for screen in bpy.data.screens:
        for area in screen.areas:
            for space in area.spaces:
                if space.type == "FILE_BROWSER" and space.params:
                    space.params.directory = b"/" * 1023
                    space.params.directory = b"//"
                if space.type == "SEQUENCE_EDITOR" and space.view_type == "SEQUENCER":
                    space.show_markers = True
                    space.show_seconds = True
                    space.timeline_overlay.show_strip_source = False
                    space.timeline_overlay.show_strip_name = True
                    space.timeline_overlay.show_strip_duration = True
                    space.timeline_overlay.show_thumbnails = True


def main():
    if not bpy.app.background or not bpy.app.factory_startup or bpy.context.workspace.name != "Video Editing":
        raise RuntimeError("Use --background --factory-startup --app-template Video_Editing")
    if "--" not in sys.argv or sys.argv.index("--") != len(sys.argv) - 2:
        raise ValueError("Pass the completed film directory after --")
    os.chdir(Path(sys.argv[-1]).resolve(strict=True))
    project = Path.cwd() / "Rebrab.blend"
    if os.path.lexists(project):
        raise FileExistsError("Rebrab.blend already exists. Keep the edited project before rebuilding.")
    with Path("Cues.csv").open(newline="", encoding="utf-8") as stream:
        cues = {row["cue"]: int(row["frame_60fps"]) for row in csv.DictReader(stream)}
    main_scene = bpy.context.scene
    main_scene.name = "01   Full film"
    prepare(main_scene, "1080p", cues)
    prepare(bpy.data.scenes.new("02   4K master"), "4K", cues)
    prepare(bpy.data.scenes.new("03   Portrait"), "Portrait", cues)
    instruments = sorted(Path("Sound/Instruments").glob("*.wav"))
    if instruments:
        if len(instruments) != 9:
            raise ValueError("Use all nine instrument tracks for the remix")
        prepare(bpy.data.scenes.new("04   Instruments in 4K"), "4K", cues, instruments)
    layout()
    if "FINISHED" not in bpy.ops.wm.save_as_mainfile(
        filepath=str(project), compress=True, relative_remap=False
    ):
        raise RuntimeError("Could not write project")


if __name__ == "__main__":
    main()
