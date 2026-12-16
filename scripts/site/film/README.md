# Rebrab launch film

The camera follows a row of icons into a Mac menu bar. The filled Rebrab square
becomes a keycap, and the row at the pointer turns into Search. Applying Work
brings five icons back to the menu bar. They turn edge-on and fold into the badge.

The desktop is an illustration. Option B is an example user assignment.
The wide and portrait cameras share one 23.55-second timeline. Both films use the
original instrumental *Liquid Temper* and synthesized sound effects. There is no speech.

## Make a proof

The production setup used Python 3.13.18, Blender 5.3 and FFmpeg 9.1 with libx264,
AAC and ffprobe. Use macOS or Linux. Run these commands from the repository root.

```sh
python3.13 -m venv .build/site/art
py=.build/site/art/bin/python
src=scripts/site/film
"$py" -m pip install --only-binary=:all: -r "$src/requirements.txt"
"$py" -B "$src/test_film.py"
"$py" -B "$src/film.py" .build/site/proof --draft --cpu --layout wide
```

The tests regenerate the music and effects in a temporary directory and compare
both website films with that mix, including 150 ms around each of the 29 cues.
They also check the key contacts, beat timings,
frame metadata and resume safeguards. They run without Blender. A deliberate
one-sample delay checks that the audio test can detect a shifted track.

Play `.build/site/proof/Draft-wide.mp4`. A draft keeps all 1,413 frames and the
finished sound. It uses a 640-pixel long edge, two Cycles samples and a single
exposure for the graphics. Expect noise in reflections and hard edges in motion.
Use `--layout vertical` for the portrait camera, or omit the option for both.

The builder looks for `blender` on PATH and then in Applications. Supply
`--blender /path/to/blender` for another location. On macOS the default is Metal.
Use `--cpu` to render without it. Linux uses the CPU. Set `--workers 1` to reduce
memory use. The argument sets the Blender thread count and the number of
compositing processes.

## Render both cameras

A production run can take several hours and tens of gigabytes of temporary space.
Use a separate build directory for each version. Keep the rendered files there
until you have verified the exports. The build never installs a film on the website.

```sh
job=.build/site/production
"$py" -B "$src/film.py" "$job"
```

To continue an interrupted run, append `--resume` to the same command. The builder
checks source hashes, renderer version, package versions, frame sizes and PNG
integrity. It reuses completed frames and regenerates the sound and movies. Use
a new folder after editing the sources. Keep any manual changes outside the build.

| Output | Contents |
| --- | --- |
| `Rebrab-4K.mp4` and `Rebrab-1080p.mp4` | Landscape masters |
| `Rebrab-Portrait.mp4` | Independently framed 1080 × 1920 master |
| `Site/` | Two smaller, fast-start HD files for the website |
| `Studio/` | Three animated Blender sets for each camera |
| `Picture/` | The three H.264 master tracks without sound |
| `Score/` | The score from its first downbeat, nine instruments and beat times |
| `Sound/` | Film-length 24-bit stereo WAVs including a full mix, isolated effects and aligned instruments |
| `Cues.csv` | Action names, beat positions, sample numbers and frame numbers |
| `Verification-*.json` | Checksums, timing, loudness and synchronization results |
| `Cache/` | Intermediate PNGs and silent web encodes |

Use `--target sets` or `--target sound` with a new output folder to build just the
animated sets or the audio. [Ember](ember.py) draws the wallpaper. [Shapes](shapes.py)
builds contours from [the site symbols](../../../site/index.html) and the local
[Geist font](../../../site/geist-OFL.txt). [Studio](studio.py) animates the meshes,
camera, lighting, focus and key travel. [Picture](picture.py) composites the 3D
plates with [the desktop](desktop.py), [Search](search.py) and [the title](lockup.py).
It samples the graphics in linear light over the same shutter interval as Blender.
Once the camera stops, the compositor blends two exposures of the stationary
badge to settle the reflections on its rim. Edit frames 1253 and 1322 to adjust
that light change. The final image holds for the last 1.5 seconds of music.

## Edit in Blender

After a full build of both layouts, run the following command. Set `blender` to
the executable on your system.

```sh
blender=/Applications/Blender.app/Contents/MacOS/Blender
"$blender" --background --factory-startup --app-template Video_Editing \
  --disable-autoexec -noaudio --python-exit-code 1 \
  --python "$src/timeline.py" -- "$job"
```

Open `Rebrab.blend` from the build directory. Keep `Sound/` and `Picture/` beside it.
Hover over the timeline and press Home to fit the cut. Choose a scene for HD, 4K,
portrait or the 4K instrument mix. The top strip is the locked picture. Music,
air, contact and metal are separate tracks beneath it. The instrument mix splits
the music into nine parts. Render Animation writes to `Exports/`. Choose a different
name before rendering again if you want to keep a previous export.

The six projects under `Studio/` contain editable keyframes, meshes, materials and
cameras. In a copy of a build, render a changed set to the corresponding
`Cache/plates/<layout>/<shot>/` directory. Keep the original frame numbers and
RGBA format. Recompose the affected frames with [picture.py](picture.py) before
running the builder with `--resume`. For example, after replacing the wide keyboard
plates, run the following command.

```sh
"$py" -B "$src/picture.py" "$job" --take "$job/Cache/plates" --side 3840 \
  --frames 432:567 --out "$job/Cache/frames/wide" --workers 4
```

## Change the music

The [score](liquid_temper.py) generates every note, percussion hit and room response
from oscillators and seeded noise. The [sound design](foley.py) adds air movements,
key contacts, clicks and metal. Time is measured in 48 kHz samples. The first
downbeat is at sample 9,600, or frame 12. Each beat lasts 23,340 samples, about
123.3933 BPM. The last chord falls at 21.595 seconds. The 48-beat score leaves
480 samples after its decay. All frame and sample numbers start at zero.

The web files use 256 kbps stereo AAC and the masters target 320 kbps. FFmpeg
9.1 can give the brief clicks and metal strikes more bits during a dense beat.
Older encoders without the AAC average bitrate option use their default mode.

To replace the score, prepare a 48 kHz stereo WAV with either 1,120,320 sample
frames from the first downbeat or 1,130,400 frames including the lead and tail.
Let the music fade to silence before the end. Use material you can distribute.

```sh
"$py" -B "$src/rescore.py" "$job/Picture" cue.wav .build/site/new-mix
```

[Rescore](rescore.py) creates a new directory, remixes the effects, copies the
video streams without re-encoding and checks the results. [Verify](verify.py)
also runs independently. It checks every frame timestamp, stream duration, color
tags, decoded stereo offset, signal correlation, loudness, peak and final silence.

```sh
"$py" -B "$src/verify.py" "$job/Rebrab-4K.mp4" "$job/Sound/Mix.wav" \
  --size 3840 2160 --picture "$job/Picture/Rebrab-4K.mp4"
```

Different renderers and encoders can produce different bytes. Review the motion,
sound and text before publishing. The code, original music, artwork and film are
licensed under [GPL-3.0-only](../../../LICENSE). Geist is distributed under the
[SIL Open Font License](../../../site/geist-OFL.txt).
