// Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
// Optional browser checks. Serve the files in memory with no server or external network.
const { chromium } = require("playwright-core");
const path = require("node:path");
const fs = require("node:fs");
const assert = require("node:assert/strict");
const site = path.resolve(__dirname, "../../site");
const origin = "https://amanthanvi.github.io/rebrab-macos/";
const widths = [320, 360, 390, 520, 521, 730, 731, 768, 900, 1024, 1280, 1440, 1920];
const assets = new Set(["index.html", "styles.css", "site.js", "app-icon.png", "favicon.svg", "valley.webp"]);

async function check(browser, width, js, theme) {
  const page = await browser.newPage({
    viewport: { width, height: 850 }, colorScheme: theme, javaScriptEnabled: js, reducedMotion: "reduce"
  });
  const errors = [];
  page.on("pageerror", error => errors.push(error.name));
  page.on("console", message => { if (message.type() === "error") errors.push("console error"); });
  await page.route("**/*", route => {
    const url = route.request().url();
    const name = url.slice(origin.length) || "index.html";
    if (url.startsWith(origin) && assets.has(name)) return route.fulfill({ path: path.join(site, name) });
    errors.push("unexpected request");
    return route.abort();
  });
  await page.goto(origin);
  assert((await page.locator("main").ariaSnapshot()).includes('radio "Revealed" [checked]'));
  assert.equal(await page.getByRole("link", { name: "Download for Mac" }).count(), 2);
  assert(await page.evaluate(() => document.body.scrollWidth <= innerWidth));
  for (const target of ["before", "after", "revealed"]) {
    await page.locator('label[for="' + target + '"]').click();
    assert(await page.locator("#" + target).isChecked());
    await page.locator("#desc-" + target).waitFor({state: "visible", timeout: 2000});
    for (const [region, shown] of [[".tray", "revealed"], [".crowd", "before"]]) {
      const visible = await page.locator(region).evaluate(element => {
        const style = getComputedStyle(element);
        return style.visibility === "visible" && style.opacity === "1" && element.offsetWidth > 0;
      });
      assert.equal(visible, target === shown, region + " at " + width + " for " + target);
    }
    const fits = await page.evaluate(() => {
      const rect = selector => document.querySelector(selector).getBoundingClientRect();
      const desktop = rect(".desktop"), tray = rect(".tray"), notch = rect(".notch"), fixed = rect(".fixed");
      const crowd = rect(".crowd");
      return fixed.right <= desktop.right && tray.left >= desktop.left && tray.right <= desktop.right &&
        rect(".finder").right < notch.left + 1 && rect(".status").left >= notch.right - 1 &&
        [...document.querySelectorAll(".crowd .gl")].every(icon => {
          const r = icon.getBoundingClientRect();
          return r.top >= crowd.bottom || (r.left >= crowd.left - 1 && r.right <= crowd.right + 1);
        });
    });
    assert(fits, "menu bar and example tray must fit at " + width);
  }
  if (js) {
    await page.getByRole("button", { name: "Show hidden icons in the example" }).click();
    assert(await page.locator("#after").isChecked());
    assert.equal(await page.locator("[data-toggle]").getAttribute("aria-pressed"), "false");
    await page.locator("#after").focus();
    await page.keyboard.press("ArrowRight");
    assert(await page.locator("#revealed").isChecked());
  }
  await page.locator("summary").nth(1).focus();
  await page.keyboard.press("Enter");
  assert(await page.locator("details").nth(1).getAttribute("open") !== null);
  assert.deepEqual(errors, []);
  if (js && [360, 1440].includes(width)) {
    // Run axe separately from the page's own request checks, with its stylesheet fetching disabled.
    const source = fs.readFileSync(require.resolve("axe-core/axe.min.js"), "utf8");
    const failures = await page.evaluate(source + "\n;axe.run(document,{preload:false,runOnly:" +
      '["wcag2a","wcag2aa","wcag21a","wcag21aa","wcag22aa","best-practice"]})' +
      ".then(result => result.violations.map(v => v.id))");
    assert.deepEqual(failures, []);
    assert.deepEqual(errors, []);
  }
  await page.close();
}

(async () => {
  const browser = await chromium.launch({ channel: "chrome", args: ["--disable-background-networking"] });
  try {
    for (const width of widths) {
      const theme = widths.indexOf(width) % 2 ? "dark" : "light";
      await check(browser, width, true, theme);
      if ([320, 520, 1440, 1920].includes(width)) await check(browser, width, false, theme);
    }
    console.log("Verified 13 widths, light and dark, keyboard, script-free controls and two axe scans.");
  } finally {
    await browser.close();
  }
})().catch(error => {
  console.error(error.message.split("\n").slice(0, 6).join("\n"));
  process.exitCode = 1;
});
