# Rebrab website

The [homepage](https://rebrab.app/) is a static page. The menu bar is
an illustration. All four views, questions and download links work without JavaScript.
With JavaScript, you can click the Rebrab icon, search the sample icons and choose one
with the keyboard or pointer. Choose **Watch video** to load the film.
Tall windows get the portrait cut. Rotating the display keeps playback at the same
point. Opening the link directly or with scripts off gives you the landscape cut.
The site uses no analytics, cookies, local storage or third-party requests.

## Publish

Cloudflare serves [rebrab.app](https://rebrab.app/) and redirects `www` and HTTP to
the HTTPS root. The [Worker](../scripts/site/worker.mjs) serves the eleven files
selected by [the checker](../scripts/check-site.py). It prevents changes to the HTML
in transit and streams byte ranges so players can seek in either film.

Run the [Pages workflow](../.github/workflows/pages.yml) on `main` after publishing
the release. It checks the disk image and source archive against the published
checksums and refreshes the old homepage's HTTPS redirect. Direct links to the films
and images on Pages still work. Leave the custom domain field in GitHub Pages empty.
Cloudflare handles the certificate and hosts the site. After the workflow passes,
use a clean checkout of the same commit and a Wrangler login for the domain.
From the repository root, run

```sh
node --test scripts/site/worker.test.mjs
stage=$(mktemp -d)
python3 scripts/check-site.py --stage-worker "$stage/rebrab-site" &&
  wrangler deploy --config "$stage/rebrab-site/wrangler.json"
python3 scripts/check-site.py --live
```

The generated project keeps the Worker and configuration outside the public files.
The live check verifies the `www` redirect, compares every file with this checkout
and checks the beginning, middle and end of both films over HTTPS. If a deployment
is still propagating, repeat the live check before announcing it.

The page, font license and social card share a 300 KB budget. Each film has a
12 MB limit and a pinned SHA-256 digest. The player requests one version per viewing.

Update the versioned links, release number and OS requirement with the app. Keep the
permissions and migration instructions consistent with the [setup guide](../docs/GETTING_STARTED.md).

## Browser checks

The checks use the production origin with local files intercepted in memory. They cover
30 viewport widths, both color schemes, keyboard navigation, search, both camera
layouts, rotation, seeking, failed playback, script-free views and accessibility scans. With Node.js and Chrome installed,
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
[film](../scripts/site/film/README.md) are original work. The player has a text
description of the action. The film shows an illustrated Mac desktop, an example
shortcut and a saved profile. Its [instrumental score](../scripts/site/film/liquid_temper.py)
and [sound effects](../scripts/site/film/foley.py) are synthesized from scratch.
There is no speech. See [NOTICE](../NOTICE) for licenses.

The [film guide](../scripts/site/film/README.md) covers Blender, the two renders,
the editor and audio checks. To refresh the website illustration and social card,
use the same Python environment and the Chrome setup above. These commands
replace the two corresponding site images.

```sh
.build/site/art/bin/python scripts/site/landscape.py --master .build/site/coast.png
node scripts/site/card.cjs
```

Review both finished films before copying them to [rebrab.mp4](rebrab.mp4) and
[rebrab-portrait.mp4](rebrab-portrait.mp4). Update the two `FILM_SHA256` entries
in [the checker](../scripts/check-site.py), rerun the browser checks and stage the
page in a new folder with `python3 scripts/check-site.py --stage .build/site/public`.
