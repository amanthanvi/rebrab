// Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
// Render the social card from the same local artwork and UI as the live page.
const { chromium } = require("playwright-core");
const path = require("node:path");
const assert = require("node:assert/strict");
const { site, loadSite } = require("./local.cjs");

(async () => {
  const browser = await chromium.launch({ channel: "chrome", args: ["--disable-background-networking"] });
  try {
    // These rules style the screenshot only. Production serves no inline CSS.
    const page = await browser.newPage({
      viewport: { width: 1200, height: 630 }, colorScheme: "light",
      reducedMotion: "reduce", bypassCSP: true
    });
    const { errors, requests } = await loadSite(page);
    await page.addStyleTag({ content: [
      ".nav nav, .hero > p, .actions, .switcher, .reading, footer { display:none }",
      ".wrap { width: 1080px }",
      ".nav { justify-content:center; padding:49px 0 0 }",
      ".brand { font-size:37px; gap:10px }",
      ".hero { padding-top:20px }",
      "h1 { font-size:77px }",
      ".demo { margin-top:48px }",
      ".desktop { height:308px }",
    ].join("\n") });
    assert(await page.evaluate(() => document.fonts.check("37px Geist")));
    assert(requests.includes("geist-latin.woff2") && requests.includes("coast.webp"));
    assert(!requests.some(name => name.endsWith(".mp4")));
    assert.deepEqual(errors, []);
    await page.screenshot({ path: path.join(site, "rebrab.jpg"), type: "jpeg", quality: 90 });
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error.message.slice(0, 180)); process.exitCode = 1; });
