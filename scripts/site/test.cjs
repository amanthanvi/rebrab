// Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
// Serve the reviewed files in memory with no server or external network.
const { chromium, webkit, firefox } = require("playwright-core");
const fs = require("node:fs");
const assert = require("node:assert/strict");
const { loadSite, origin } = require("./local.cjs");

const widths = [
  320, 360, 370, 371, 390, 427, 428, 520, 521, 566, 567, 700, 701, 730, 731,
  755, 756, 768, 860, 861, 900, 911, 912, 1024, 1088, 1089, 1090, 1280, 1440, 1920,
];
const audit = fs.readFileSync(require.resolve("axe-core/axe.min.js"), "utf8");
let audits = 0;

async function axe(page) {
  // No fetches from axe. Production CSP remains active.
  const failures = await page.evaluate(audit + "\n;axe.run(document,{preload:false,runOnly:" +
    '["wcag2a","wcag2aa","wcag21a","wcag21aa","wcag22aa","best-practice"]})' +
    ".then(r => r.violations.map(v => [v.id,v.nodes[0].target]))");
  assert.deepEqual(failures, []);
  audits++;
}

async function layout(page, width, state) {
  const errors = await page.evaluate(selected => {
    const rect = selector => document.querySelector(selector).getBoundingClientRect();
    const desktop = rect(".desktop"), tray = rect(".tray"), notch = rect(".notch");
    const finder = rect(".finder"), status = rect(".status"), search = rect(".lookup");
    const errors = [];
    if (document.body.scrollWidth > innerWidth) errors.push("horizontal scroll");
    if (finder.width && finder.left < desktop.left) errors.push("Finder clipped");
    if (notch.width && finder.right > notch.left - 5) errors.push("Finder touches notch");
    if (status.left < (notch.width ? notch.right : finder.width ? finder.right : desktop.left) + 5 ||
        status.right > desktop.right) errors.push("menu bar overlap");
    if (getComputedStyle(document.querySelector(".tray")).visibility !==
        (selected === "revealed" ? "visible" : "hidden")) errors.push("tray visibility");
    if (tray.left < desktop.left + 4 || tray.right > desktop.right - 4) errors.push("tray clipped");
    if ((selected === "search") !== (search.width > 0) || search.bottom > desktop.bottom - 4) {
      errors.push("search panel");
    }
    const icons = [...document.querySelectorAll(".crowd .gl")].map(icon => icon.getBoundingClientRect());
    if (icons.length !== 8 || icons.some(icon => selected === "before" ?
        icon.width < 12 || icon.left < status.left - 1 || icon.right > rect(".fixed").left : icon.width)) {
      errors.push("crowded icons");
    }
    if ([...document.querySelectorAll(".switcher label, .actions a")].some(element => {
      const bounds = element.getBoundingClientRect();
      return bounds.x < 3 || bounds.right > innerWidth - 3 || bounds.height < 32;
    })) errors.push("control size");
    return errors;
  }, state);
  assert.deepEqual(errors, [], width + "px, " + state + " " + errors.join(", "));
}

async function searchDemo(page) {
  const query = page.getByRole("combobox", { name: "Search sample icons" });
  const options = page.getByRole("option");
  await query.fill("  tIMeR ");
  assert.deepEqual(await options.allTextContents(), ["TimerHidden"]);
  await page.keyboard.press("Enter");
  assert(await page.locator("#revealed").isChecked());
  assert.equal(await page.locator(".tray .found use").getAttribute("href"), "#i-timer");
  await page.keyboard.press("ArrowRight");
  assert(await page.locator("#search").isChecked());
  await query.fill("not a match");
  assert(await page.getByText("No matching icons").isVisible());
  assert.equal(await query.getAttribute("aria-activedescendant"), null);
  await page.keyboard.press("Enter");
  assert(await page.locator("#search").isChecked());
  await page.keyboard.press("Escape");
  assert.equal(await options.count(), 8);
  await page.keyboard.press("ArrowUp");
  assert.equal(await page.getByRole("option", { selected: true }).textContent(), "VPNHidden");
  assert(await page.locator("#sample-icons").evaluate(list => list.scrollTop > 0));
  await page.keyboard.press("ArrowDown");
  assert.equal(await page.getByRole("option", { selected: true }).textContent(), "Cloud SyncHidden");
  assert(await page.locator("#sample-icons").evaluate(list => list.scrollTop === 0));
  await page.keyboard.press("Escape");
  assert(await page.locator("#revealed").isChecked());
  await page.locator("label[for=search]").click();
  await query.fill("ea");
  await page.getByRole("option", { name: /Headphones/ }).click();
  assert.equal(await page.locator(".tray .found use").getAttribute("href"), "#i-headphones");
}

const films = requests => requests.filter(name => name.endsWith(".mp4"));

async function playerBounds(page, portrait) {
  const bounds = await page.evaluate(() => {
    const rect = selector => document.querySelector(selector).getBoundingClientRect();
    const movie = rect("video"), close = rect("dialog button");
    return {
      visible: [movie, close].every(r => r.width > 40 && r.height > 40 && r.top >= 0 && r.left >= 0 &&
        r.right <= innerWidth && r.bottom <= innerHeight),
      clear: close.bottom <= movie.top || close.left >= movie.right,
      ratio: movie.width / movie.height
    };
  });
  assert(bounds.visible && bounds.clear && Math.abs(bounds.ratio - (portrait ? 9 / 16 : 16 / 9)) < 0.002,
    "Player or close button out of bounds at " + JSON.stringify(page.viewportSize()) + " " + JSON.stringify(bounds));
}

async function film(page, requests, failVideo) {
  const link = page.locator("#film"), video = page.locator("video");
  const { width, height } = page.viewportSize();
  const portrait = height > width;
  const file = portrait ? "rebrab-portrait.mp4" : "rebrab.mp4";
  const other = portrait ? "rebrab.mp4" : "rebrab-portrait.mp4";
  assert.equal(await link.getAttribute("href"), "rebrab.mp4");
  assert.equal(await link.getAttribute("data-portrait"), "rebrab-portrait.mp4");
  assert.equal(await video.getAttribute("src"), null);
  assert.deepEqual(films(requests), []);
  // The link stays a normal link on modified clicks, even when a modal is supported.
  assert(await link.evaluate(a => {
    const click = new MouseEvent("click", { bubbles: true, cancelable: true, metaKey: true });
    let ordinary;
    document.addEventListener("click", event => {
      ordinary = !event.defaultPrevented;
      event.preventDefault();
    }, { once: true });
    a.dispatchEvent(click);
    return ordinary && !document.querySelector("dialog").open;
  }));
  await link.focus();
  await page.keyboard.press("Enter");
  const modal = page.getByRole("dialog", { name: "Rebrab launch video" });
  await modal.waitFor();
  assert.equal(await video.getAttribute("src"), file);
  await playerBounds(page, portrait);
  if (failVideo) {
    const fallback = page.getByRole("link", { name: "Download the video" });
    await fallback.waitFor();
    assert.equal(await fallback.getAttribute("download"), portrait ? "Rebrab-portrait.mp4" : "Rebrab.mp4");
    assert.equal(await fallback.getAttribute("href"), file);
  } else {
    await page.waitForFunction(() => {
      const movie = document.querySelector("video");
      return movie.currentTime > 0 || movie.error !== null;
    });
    const mediaError = await video.evaluate(v => v.error?.code);
    assert(!mediaError, "Playback failed with MediaError " + mediaError +
      ". Check H.264 and AAC support in this browser build and test the release browser.");
    // Firefox supports the playsinline attribute without exposing the IDL property.
    assert(await video.evaluate((v, tall) => v.videoWidth === (tall ? 1080 : 1920) &&
      v.videoHeight === (tall ? 1920 : 1080) && Math.abs(v.duration - 23.55) < 0.03 &&
      v.controls && v.hasAttribute("playsinline") && (!("playsInline" in v) || v.playsInline) &&
      !v.autoplay && !v.muted && v.preload === "none", portrait));
    await playerBounds(page, portrait);
    await axe(page);
    await video.evaluate(v => {
      v.pause();
      v.currentTime = 17.25;
    });
    await page.waitForFunction(() => {
      const v = document.querySelector("video");
      return !v.seeking && Math.abs(v.currentTime - 17.25) < 0.05;
    });
  }
  await page.setViewportSize({ width: height, height: width });
  await playerBounds(page, portrait);
  for (const [x, y] of [[320, 568], [390, 664], [393, 852], [768, 1024], [620, 620],
    [1024, 768], [568, 320], [852, 393], [1280, 720], [1920, 1080]]) {
    await page.setViewportSize({ width: x, height: y });
    await playerBounds(page, portrait);
  }
  await page.setViewportSize({ width: height, height: width });
  assert.equal(await video.getAttribute("src"), file);
  assert.deepEqual([...new Set(films(requests))], [file]);
  if (!failVideo) assert(await video.evaluate(v => v.paused && Math.abs(v.currentTime - 17.25) < 0.05));
  await page.keyboard.press("Escape");
  await page.waitForFunction(() => !document.querySelector("video").hasAttribute("src"));
  assert(await link.evaluate(a => document.activeElement === a));
  assert(await video.evaluate(v => v.paused));
  await link.click();
  await modal.waitFor();
  assert.equal(await video.getAttribute("src"), other);
  await playerBounds(page, !portrait);
  await page.getByRole("button", { name: "Close video" }).click();
  await modal.waitFor({ state: "hidden" });
  await page.waitForFunction(() => !document.querySelector("video").hasAttribute("src"));
  await link.click();
  await modal.waitFor();
  await page.mouse.click(2, 2);
  await modal.waitFor({ state: "hidden" });
  await page.waitForFunction(() => !document.querySelector("video").hasAttribute("src"));
}

async function check(browser, width, js, theme) {
  const page = await browser.newPage({
    viewport: { width, height: 850 }, colorScheme: theme, javaScriptEnabled: js, reducedMotion: "reduce"
  });
  page.setDefaultTimeout(6000);
  const failVideo = width === 768 || width === 1024;
  const { errors, requests } = await loadSite(page, { failVideo, js });
  assert.equal(await page.locator('link[rel="canonical"]').getAttribute("href"), origin);
  assert(await page.locator("#revealed").isChecked());
  assert.equal(await page.getByRole("link", { name: "Download for Mac" }).count(), 2);
  assert(requests.includes("geist-latin.woff2") && requests.includes("coast.webp"));
  assert.equal(requests.includes("site.js"), js);
  const detailed = js && [360, 1440].includes(width);
  if (detailed) await axe(page);
  for (const state of ["before", "after", "revealed", "search"]) {
    await page.locator("label[for=" + state + "]").click();
    assert(await page.locator("#" + state).isChecked());
    await layout(page, width, state);
  }
  if (detailed) {
    await axe(page);
    await searchDemo(page);
    await page.locator("label[for=search]").click();
    await page.locator(".query input").fill("");
    await layout(page, width, "search");
    await axe(page);
  }
  if (js) {
    const toggle = page.getByRole("button", { name: "Show hidden icons in the example" });
    await toggle.click();
    assert(await page.locator("#revealed").isChecked());
    await toggle.click();
    assert(await page.locator("#after").isChecked());
    assert.equal(await toggle.getAttribute("aria-pressed"), "false");
    await page.locator("#after").focus();
    await page.keyboard.press("ArrowRight");
    assert(await page.locator("#revealed").isChecked());
  } else {
    assert.equal(await page.locator(".lookup li:visible").count(), 1);
    assert(await page.locator(".query input").evaluate(field => field.readOnly));
    assert.equal(await page.locator("#film").getAttribute("href"), "rebrab.mp4");
    assert(await page.locator("[data-toggle]").isHidden());
  }
  await page.locator("summary").nth(1).focus();
  await page.keyboard.press("Enter");
  assert(await page.locator("details").nth(1).getAttribute("open") !== null);
  assert.deepEqual(films(requests), []);
  if (detailed || (js && failVideo)) await film(page, requests, failVideo);
  assert.deepEqual(errors, []);
  await page.close();
}

(async () => {
  const engine = process.argv[2] || "chrome";
  const browsers = new Map([["chrome", chromium], ["webkit", webkit], ["firefox", firefox]]);
  assert(browsers.has(engine), "Choose chrome, webkit or firefox.");
  const browser = await browsers.get(engine).launch(engine === "chrome"
    ? { channel: "chrome", args: ["--disable-background-networking"] } : {});
  try {
    for (const [index, width] of widths.entries()) {
      const theme = index % 2 ? "dark" : "light";
      await check(browser, width, true, theme);
      if ([320, 520, 1440, 1920].includes(width)) await check(browser, width, false, theme);
    }
    console.log("Verified " + engine + " at " + widths.length + " widths, light and dark, keyboard, search, " +
      "script-free controls, both cameras, rotation, seeking, media failure and " + audits + " axe scans.");
  } finally {
    await browser.close();
  }
})().catch(error => {
  console.error(error.message.split("\n").slice(0, 10).join("\n"));
  if (error.stack) console.error(error.stack.match(/test\.cjs:\d+:\d+/g));
  process.exitCode = 1;
});
