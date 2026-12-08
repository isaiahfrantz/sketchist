/**
 * Debug: measure editor shell layout (topbar/main/toolbar/canvas) against the
 * viewport at several sizes; screenshot each. Usage:
 *   node e2e/debug-layout.mjs [url]
 * (run.mjs skips files starting with "debug")
 */
import { chromium } from "playwright-core";
import { existsSync } from "node:fs";

const url = process.argv[2] ?? "http://localhost:5173/";
const exe = [
  process.env.GPEN_E2E_BROWSER,
  "/usr/bin/microsoft-edge", "/usr/bin/brave-browser", "/usr/bin/vivaldi-stable",
  "/usr/bin/google-chrome", "/usr/bin/chromium",
].filter(Boolean).find((b) => existsSync(b));
if (!exe) throw new Error("no Chromium-family browser found");

const sizes = [
  { width: 1280, height: 800, name: "desktop-1280x800" },
  { width: 1024, height: 600, name: "small-1024x600" },
  { width: 800, height: 480, name: "tiny-800x480" },
];

const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
try {
  for (const size of sizes) {
    const dpr = Number(process.env.DPR ?? 1);
    const context = await browser.newContext({
      viewport: { width: size.width, height: size.height }, deviceScaleFactor: dpr,
    });
    const page = await context.newPage();
    await page.goto(url);
    await page.waitForSelector("#shelf h1");
    await page.click(".newbook");
    await page.fill(".modal input[type=text]", "Layout debug");
    await page.click('[data-template="single"]');
    await page.click("[data-create]");
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.waitForTimeout(500);

    const m = await page.evaluate(() => {
      const r = (sel) => {
        const el = document.querySelector(sel);
        if (!el) return null;
        const b = el.getBoundingClientRect();
        return { top: Math.round(b.top), bottom: Math.round(b.bottom), h: Math.round(b.height), w: Math.round(b.width) };
      };
      return {
        innerH: innerHeight, innerW: innerWidth,
        docScrollH: document.documentElement.scrollHeight,
        bodyScrollH: document.body.scrollHeight,
        root: r("#root"), editor: r("#editor"), topbar: r("#topbar"),
        main: r("#main"), side: r("#side"), canvasWrap: r("#canvasWrap"),
        view: r("#view"), toolbar: r("#toolbar"),
        toolbarBtns: document.querySelectorAll("#toolbar button").length,
      };
    });
    console.log(`\n=== ${size.name} ===`);
    console.log(JSON.stringify(m, null, 1));
    const off = m.toolbar ? m.toolbar.bottom - m.innerH : null;
    console.log(`toolbar bottom vs viewport: ${off > 0 ? `OFF-SCREEN by ${off}px` : "ok"}`);
    await page.screenshot({ path: `/tmp/gpen-layout-${size.name}.png` });
    await context.close();
  }
} finally {
  await browser.close();
}