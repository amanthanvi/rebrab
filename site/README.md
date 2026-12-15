# Rebrab website

The [website](https://amanthanvi.github.io/rebrab-macos/) is a static page. Its menu bar
demonstration is an illustration. The three radio controls, questions and links work without
JavaScript. The script also makes the Rebrab icon clickable. All images, scripts and styles
load from the same origin. The page has no analytics, external fonts or browser storage.

## Publish

Run `python3 scripts/check-site.py` from the checkout root. The [Pages workflow](../.github/workflows/pages.yml)
runs on demand from main and publishes only the seven approved web assets. The workflow also
checks that the versioned downloads are available. Update the links, release number and OS
requirement with the app. Keep the permissions and limitations in sync with the
[setup guide](../docs/GETTING_STARTED.md).

## Browser checks and images

Open `index.html` directly to try the page. The optional tests route the local files into a
headless Chrome session, with no external requests. They exercise the demo and FAQ by keyboard,
check common viewport sizes and both color schemes, disable JavaScript for selected cases and
run axe on two screen sizes. From the repository root, with Node.js and Chrome installed, run

```sh
npm install --prefix .build/site --ignore-scripts playwright-core@1.66.0 axe-core@4.14.1
NODE_PATH="$PWD/.build/site/node_modules" node scripts/site/test.cjs
```

The landscape comes from [landscape.py](../scripts/site/landscape.py), which uses Python,
NumPy and Pillow. The [social card renderer](../scripts/site/card.cjs) uses the same local
artwork as the page. Regenerate them only when changing the art or hero.

```sh
python3 scripts/site/landscape.py
NODE_PATH="$PWD/.build/site/node_modules" node scripts/site/card.cjs
```

Review regenerated images before committing. System fonts and image encoders can change
the result. The shipped page requires no package manager or build step.
