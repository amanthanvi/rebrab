// Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
// Serve the reviewed files in memory with no server or external network.
const { chromium, webkit, firefox } = require("playwright-core");
const fs = require("node:fs");
const assert = require("node:assert/strict");
const { loadSite } = require("./local.cjs");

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

async function film(page, requests, failVideo) {
  const link = page.locator("#film");
  assert.equal(await link.getAttribute("href"), "rebrab.mp4");
  const video = page.locator("video");
  assert.equal(await video.getAttribute("src"), null);
  assert(!requests.includes("rebrab.mp4"));
  await link.focus();
  await page.keyboard.press("Enter");
  const modal = page.getByRole("dialog", { name: "Rebrab launch video" });
  await modal.waitFor();
  if (failVideo) {
    const fallback = page.getByRole("link", { name: "Download the video" });
    await fallback.waitFor();
    assert.equal(await fallback.getAttribute("download"), "Rebrab.mp4");
    assert.equal(await fallback.getAttribute("href"), "rebrab.mp4");
  } else {
    await page.waitForFunction(() => {
      const movie = document.querySelector("video");
      return movie.currentTime > 0 || movie.error !== null;
    });
    const mediaError = await video.evaluate(v => v.error?.code);
    assert(!mediaError, "Playback failed with MediaError " + mediaError +
      ". Check H.264 and AAC support in this browser build and test the release browser.");
    assert(requests.includes("rebrab.mp4"));
    assert(await video.evaluate(v => v.videoWidth === 1920 && v.videoHeight === 1080 &&
      Math.abs(v.duration - 25.6) < 0.03 && v.controls && v.playsInline && !v.autoplay));
    await axe(page);
  }
  await page.keyboard.press("Escape");
  await page.waitForFunction(() => !document.querySelector("video").hasAttribute("src"));
  assert(await link.evaluate(a => document.activeElement === a));
  assert(await video.evaluate(v => v.paused));
  await link.click();
  await page.getByRole("button", { name: "Close video" }).click();
  await modal.waitFor({ state: "hidden" });
  await page.waitForFunction(() => !document.querySelector("video").hasAttribute("src"));
}

async function check(browser, width, js, theme) {
  const page = await browser.newPage({
    viewport: { width, height: 850 }, colorScheme: theme, javaScriptEnabled: js, reducedMotion: "reduce"
  });
  page.setDefaultTimeout(6000);
  const failVideo = width === 768;
  const { errors, requests } = await loadSite(page, { failVideo, js });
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
  assert(!requests.includes("rebrab.mp4"));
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
      "script-free controls, on-demand video, media failure and " + audits + " axe scans.");
  } finally {
    await browser.close();
  }
})().catch(error => {
  console.error(error.message.split("\n").slice(0, 10).join("\n"));
  if (error.stack) console.error(error.stack.match(/test\.cjs:\d+:\d+/g));
  process.exitCode = 1;
});
