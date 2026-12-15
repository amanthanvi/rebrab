// Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
// Render the social card from the same local artwork and UI as the live page.
const { chromium } = require("playwright-core");
const path = require("node:path");
const { pathToFileURL } = require("node:url");

const site = path.resolve(__dirname, "../../site");
(async () => {
  const browser = await chromium.launch({ channel: "chrome" });
  try {
    // These rules style the private screenshot only. Production serves no inline CSS.
    const page = await browser.newPage({
      viewport: { width: 1200, height: 630 }, colorScheme: "light",
      reducedMotion: "reduce", bypassCSP: true
    });
    await page.route("**/*", route => route.request().url().startsWith("file:")
      ? route.continue() : route.abort());
    await page.goto(pathToFileURL(path.join(site, "index.html")).href);
    await page.addStyleTag({ content: [
      ".nav nav,.lede,.actions,.compat,.states,.captions { display:none }",
      ".nav { justify-content:center; padding:48px 0 0 }",
      ".brand { font-size:36px; gap:12px }",
      ".brand img { width:70px; height:70px }",
      ".hero { padding-top:16px }",
      "h1 { font-size:90px }",
      ".demo { margin-top:50px }"
    ].join("\n") });
    await page.screenshot({ path: path.join(site, "rebrab.jpg"), type: "jpeg", quality: 93 });
  } finally {
    await browser.close();
  }
})().catch(() => { console.error("Could not render the local social card."); process.exitCode = 1; });
