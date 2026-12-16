// Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
// Intercept the site's real origin so fonts, CSP and byte-range requests work offline.
const path = require("node:path");
const fs = require("node:fs");

const site = path.resolve(__dirname, "../../site");
const origin = "https://amanthanvi.github.io/rebrab-macos/";
const assets = new Set([
  "index.html", "styles.css", "site.js", "app-icon.png", "favicon.svg",
  "coast.webp", "geist-latin.woff2", "rebrab.mp4", "rebrab-portrait.mp4"
]);

async function loadSite(page, { failVideo = false, js = true } = {}) {
  const errors = [], requests = [];
  page.on("pageerror", error => errors.push(error.name));
  page.on("console", message => {
    if (message.type() === "error") errors.push(message.text().split("\n")[0].slice(0, 180));
  });
  await page.route("**/*", async route => {
    const request = route.request();
    const url = request.url();
    const name = url.slice(origin.length) || "index.html";
    if (!url.startsWith(origin) || !assets.has(name)) {
      const parsed = new URL(url);
      const originOnly = parsed.origin === new URL(origin).origin;
      // WebKit draws its native video controls from in-memory, same-origin blobs.
      if (originOnly && parsed.protocol === "blob:" && request.resourceType() === "image") return route.continue();
      const kind = originOnly ? parsed.protocol + " (same origin)" : "other origin";
      errors.push("Unexpected " + request.resourceType() + " " + kind + (parsed.hash ? " (fragment)" : ""));
      return route.abort();
    }
    requests.push(name);
    const file = path.join(site, name);
    if (!name.endsWith(".mp4")) return route.fulfill({ path: file });
    if (failVideo) return route.fulfill({ contentType: "video/mp4", body: "invalid video" });
    const range = /^bytes=(\d+)-(\d*)$/.exec(request.headers().range);
    if (!range) return route.fulfill({ path: file });
    const data = fs.readFileSync(file);
    const first = Number(range[1]), last = Math.min(Number(range[2] || data.length - 1), data.length - 1);
    if (first > last) return route.fulfill({ status: 416 });
    return route.fulfill({
      status: 206, contentType: "video/mp4", body: data.subarray(first, last + 1),
      headers: { "Accept-Ranges": "bytes", "Content-Range": "bytes " + first + "-" + last + "/" + data.length }
    });
  });
  await page.goto(origin);
  // Firefox disables page timers and font promises when scripts are disabled.
  if (js) await page.waitForFunction(() => document.fonts.status === "loaded", null, { timeout: 6000 });
  return { errors, requests };
}

module.exports = { site, origin, loadSite };
