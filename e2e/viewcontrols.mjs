/**
 * View controls + keyboard shortcuts E2E (DESIGN §6.29/§6.30): full-width
 * default on open, fit W/H buttons, zoom ±, percent dropdown, registry-driven
 * keys (incl. a rebind made on the config page), side-panel toggle, and the
 * portrait wrap (wrapped bars + overlay sidebar). Runs via run.mjs.
 */
import { chromium } from "playwright-core";
import { existsSync } from "node:fs";

const BROWSER_CANDIDATES = [
  process.env.GPEN_E2E_BROWSER,
  "/usr/bin/microsoft-edge",
  "/usr/bin/brave-browser",
  "/usr/bin/vivaldi-stable",
  "/usr/bin/google-chrome",
  "/usr/bin/chromium",
].filter(Boolean);

const failures = [];
function check(name, ok, detail = "") {
  if (ok) console.log(`  PASS  ${name}`);
  else { failures.push(name); console.log(`  FAIL  ${name}${detail ? ` — ${detail}` : ""}`); }
}

export async function runSpec({ url }) {
  failures.length = 0;
  const exe = BROWSER_CANDIDATES.find((b) => existsSync(b));
  if (!exe) throw new Error("no Chromium-family browser found (set GPEN_E2E_BROWSER)");
  console.log(`View-controls E2E browser: ${exe}`);
  const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
  const viewOf = (page) => page.evaluate(() => ({
    scale: window.__gpen.view.scale, ox: window.__gpen.view.ox,
    wrap: { w: document.getElementById("view").parentElement.clientWidth,
            h: document.getElementById("view").parentElement.clientHeight },
  }));
  try {
    const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const page = await ctx.newPage();
    await page.goto(url);
    await page.waitForSelector("#shelf h1");

    // ---------- config page: rebind fit-width to a free key ----------
    await page.click("[data-settings-link]");
    await page.waitForSelector("[data-prefs-tabs]");
    await page.click("[data-tab=shortcuts]");
    await page.waitForSelector("[data-sc-row='view.fitWidth']");
    const rowBtn = page.locator("[data-sc-row='view.fitWidth'] [data-sc-combo]");
    check("config page lists the fit-width action with its default combo",
      (await rowBtn.textContent()) === "[", await rowBtn.textContent());
    await rowBtn.click();
    await page.waitForFunction(() =>
      document.querySelector("[data-sc-row='view.fitWidth'] [data-sc-combo]").textContent.includes("press"));
    await page.keyboard.press("g");
    await page.waitForTimeout(150);
    check("rebinding captures the new combo (g)", (await rowBtn.textContent()) === "g",
      await rowBtn.textContent());
    // conflict: rebind fit-height onto the same key is rejected
    const fhBtn = page.locator("[data-sc-row='view.fitHeight'] [data-sc-combo]");
    await fhBtn.click();
    await page.keyboard.press("g");
    await page.waitForTimeout(150);
    check("conflicting rebind is rejected with a message (stays in capture)",
      (await page.evaluate(() => !!document.querySelector("[data-sc-conflict]"))) &&
      (await fhBtn.textContent()) === "press keys…", await fhBtn.textContent());
    await page.keyboard.press("Escape");

    // back to the shelf; fresh context has no books yet — create one
    await page.evaluate(() => { location.hash = "/"; });
    await page.waitForSelector(".newbook");
    await page.click(".newbook");
    await page.fill(".modal input[type=text]", "View controls");
    await page.click('[data-template="single"]');
    await page.click("[data-create]");
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    const v0 = await viewOf(page);
    check("default view is full-width mode (page width spans the view, top-aligned)",
      Math.abs(v0.scale - v0.wrap.w / 1600) < 0.01 && v0.ox === 0, JSON.stringify(v0));

    await page.click("[data-fit-height]");
    await page.waitForTimeout(100);
    const v1 = await viewOf(page);
    check("fit height: whole sheet visible (scale == viewH/pageH)",
      Math.abs(v1.scale - v1.wrap.h / 2200) < 0.01, JSON.stringify(v1));

    await page.click("[data-zoom-in]");
    await page.waitForTimeout(100);
    const v2 = await viewOf(page);
    check("zoom in multiplies scale by 1.25", Math.abs(v2.scale - v1.scale * 1.25) < 0.01,
      `${v1.scale} -> ${v2.scale}`);
    await page.click("[data-zoom-out]");
    await page.waitForTimeout(100);
    const v3 = await viewOf(page);
    check("zoom out divides scale by 1.25", Math.abs(v3.scale - v1.scale) < 0.01,
      `${v2.scale} -> ${v3.scale}`);

    await page.selectOption("[data-zoom-percent]", "50");
    await page.waitForTimeout(100);
    const v4 = await viewOf(page);
    check("percent dropdown sets 50%", Math.abs(v4.scale - 0.5) < 0.001, `scale=${v4.scale}`);

    // keyboard: custom rebind (g) fits width again; = zooms; r toggles rotation
    await page.click("#view", { position: { x: 300, y: 300 } });
    await page.keyboard.press("g");
    await page.waitForTimeout(100);
    const v5 = await viewOf(page);
    check("rebound key (g) fits width", Math.abs(v5.scale - v0.wrap.w / 1600) < 0.01, `scale=${v5.scale}`);
    await page.keyboard.press("=");
    await page.waitForTimeout(100);
    const v6 = await viewOf(page);
    check("keyboard = zooms in", Math.abs(v6.scale - v5.scale * 1.25) < 0.01, `${v5.scale} -> ${v6.scale}`);
    await page.keyboard.press("r");
    await page.waitForTimeout(200);
    check("keyboard r rotates the app 90°",
      (await page.evaluate(() => document.documentElement.dataset.appRotation)) === "90");
    await page.keyboard.press("r");
    await page.waitForTimeout(200);

    // side panel toggle hides the sidebar column in landscape
    await page.click("[data-side-toggle]");
    await page.waitForTimeout(100);
    check("side toggle hides the sidebar (landscape column)",
      (await page.evaluate(() => getComputedStyle(document.getElementById("side")).display)) === "none");
    await page.click("[data-side-toggle]");
    await page.waitForTimeout(100);

    // ---------- portrait-ish window: wrapped bars + overlay sidebar ----------
    await page.setViewportSize({ width: 768, height: 1024 });
    await page.waitForTimeout(250);
    const port = await page.evaluate(() => ({
      cls: document.documentElement.classList.contains("app-portrait"),
      wrap: getComputedStyle(document.getElementById("topbar")).flexWrap,
      sidePos: getComputedStyle(document.getElementById("side")).position,
    }));
    check("portrait window: app-portrait set, bars wrap, sidebar becomes overlay",
      port.cls && port.wrap === "wrap" && port.sidePos === "absolute", JSON.stringify(port));
    await page.setViewportSize({ width: 1280, height: 900 });
    await ctx.close();
  } finally {
    await browser.close();
  }

  if (failures.length) throw new Error(`${failures.length} check(s) failed: ${failures.join("; ")}`);
  console.log("View-controls E2E: all checks passed");
}