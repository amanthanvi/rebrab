# Rebrab website

The [homepage](https://amanthanvi.github.io/rebrab-macos/) is a static page. The menu bar is
an illustration. All four views, questions and download links work without JavaScript.
With JavaScript, you can click the Rebrab icon, search the sample icons and choose one
with the keyboard or pointer. The video loads only when you choose **Watch video**.
The site uses no analytics, cookies, local storage or third-party requests.

## Publish

From the repository root, run `python3 scripts/check-site.py`. The [Pages workflow](../.github/workflows/pages.yml)
runs on demand from main. It checks the two release downloads against their published checksums
and stages the ten files listed in the checker. The page, font license and social card share
a 300 KB budget. The optional video has a separate 12 MB limit and a pinned SHA-256 digest.

Update the versioned links, release number and OS requirement with the app. Keep the
permissions and migration instructions consistent with the [setup guide](../docs/GETTING_STARTED.md).

## Browser checks

The checks use the production origin with local files intercepted in memory. They cover
30 viewport widths, both color schemes, keyboard navigation, search, video playback,
failed playback, script-free views and accessibility scans. With Node.js and Chrome installed,
run these commands from the repository root.

```sh
npm install --prefix .build/site --ignore-scripts playwright-core@1.66.0 axe-core@4.14.1
export NODE_PATH="$PWD/.build/site/node_modules"
node scripts/site/test.cjs
```

For WebKit, install its test browser and rerun the checks.

```sh
node "$NODE_PATH/playwright-core/cli.js" install webkit
node scripts/site/test.cjs webkit
```

## Artwork and video

The [coast](../scripts/site/landscape.py), [icons](../scripts/site/icons/) and
[film](../scripts/site/film/) are original work. The film uses the vector symbols from
[index.html](index.html), the local [Geist font](geist-OFL.txt) and the full landscape.
[Slipstream](../scripts/site/film/compose.py) generates the instrumental music from
oscillators, noise and filters. The 64 beats at 150 BPM give 24 frames per beat at 60 fps.
There is no speech. The dialog includes a description of the action.

To rebuild, use Python 3.11 or later, FFmpeg with libx264 and the Chrome setup above.
These commands regenerate the website's landscape and social card. The score, eight aligned
stems, beat timings, contact sheet and new video go into the ignored build folder.

```sh
work=.build/site
python3 -m venv "$work/art"
"$work/art/bin/python" -m pip install numpy scipy pillow skia-python 'fonttools[woff]'
py="$work/art/bin/python"
"$py" scripts/site/landscape.py --master "$work/coast.png"
node scripts/site/card.cjs
"$py" scripts/site/film/compose.py "$work/music" --stems
"$py" scripts/site/film/verify.py "$work/music"
"$py" scripts/site/film/film.py --width 1920 --art "$work/coast.png" --crf 18 \
  --music "$work/music/Slipstream.wav" --sheet "$work/frames.png" --output "$work/rebrab.mp4"
```

Review the new images, sound and motion before copying the film to `site/rebrab.mp4` and
updating `FILM_SHA256` in [the checker](../scripts/check-site.py). Encoders, fonts and
numerical libraries can change the result. See [NOTICE](../NOTICE) for licenses.
