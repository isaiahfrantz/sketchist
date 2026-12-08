/**
 * Debug: draw a known stroke with a REAL mouse at a known canvas position,
 * then measure where the ink actually landed (centroid of non-background
 * pixels) and report the offset. Usage:
 *   DPR=2 node e2e/debug-stroke.mjs [url]
 */
import { chromium } from "playwright-core";
import { existsSync } from "node:fs";

const url = process.argv[2] ?? "http://localhost:5173/";
const dpr = Number(process.env.DPR ?? 1);
const exe = [
  process.env.GPEN_E2E_BROWSER,
  "/usr/bin/microsoft-edge", "/usr/bin/brave-browser", "/usr/bin/vivaldi-stable",
  "/usr/bin/google-chrome", "/usr/bin/chromium",
].filter(Boolean).find((b) => existsSync(b));

const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
try {
  const context = await browser.newContext({
    viewport: { width: 1280, height: 800 }, deviceScaleFactor: dpr,
  });
  const page = await context.newPage();
  await page.goto(url);
  await page.waitForSelector("#shelf h1");
  await page.click(".newbook");
  await page.fill(".modal input[type=text]", "Stroke debug");
  await page.click('[data-template="blank"]');
  await page.click("[data-create]");
  await page.waitForSelector("#editor");
  await page.waitForFunction(() => !!window.__gpen);
  await page.waitForTimeout(300);

  // where is the canvas, in viewport coords?
  const geo = await page.evaluate(() => {
    const c = document.getElementById("view");
    const r = c.getBoundingClientRect();
    return { left: r.left, top: r.top, w: r.width, h: r.height, bw: c.width, bh: c.height, dpr: devicePixelRatio };
  });
  console.log("canvas geometry:", JSON.stringify(geo));

  // snapshot canvas pixels BEFORE the stroke
  await page.evaluate(() => {
    const c = document.getElementById("view");
    window.__before = c.getContext("2d").getImageData(0, 0, c.width, c.height);
  });

  // real mouse: drag a horizontal line at a known viewport point
  const px = geo.left + geo.w * 0.5, py = geo.top + geo.h * 0.4;
  await page.mouse.move(px - 60, py);
  await page.mouse.down();
  for (let i = 1; i <= 10; i++) await page.mouse.move(px - 60 + i * 12, py);
  await page.mouse.up();
  await page.waitForTimeout(400);

  // diff: changed pixels = exactly the stroke (no border/background noise)
  const ink = await page.evaluate(() => {
    const c = document.getElementById("view");
    const after = c.getContext("2d").getImageData(0, 0, c.width, c.height);
    const b = window.__before.data, a = after.data;
    let n = 0, sx = 0, sy = 0;
    let minX = 1e9, minY = 1e9, maxX = -1, maxY = -1;
    for (let i = 0; i < a.length; i += 4) {
      if (Math.abs(a[i] - b[i]) + Math.abs(a[i + 1] - b[i + 1]) + Math.abs(a[i + 2] - b[i + 2]) > 30) {
        const p = i / 4, x = p % c.width, y = (p / c.width) | 0;
        n++; sx += x; sy += y;
        if (x < minX) minX = x; if (x > maxX) maxX = x;
        if (y < minY) minY = y; if (y > maxY) maxY = y;
      }
    }
    if (!n) return null;
    return { n, cx: +(sx / n).toFixed(1), cy: +(sy / n).toFixed(1), minX, minY, maxX, maxY };
  });
  console.log("stroke pixels (backing px):", JSON.stringify(ink));

  if (ink) {
    // expected drag path in backing px
    const x0 = (px - 60 - geo.left) * geo.dpr, x1 = (px + 60 - geo.left) * geo.dpr;
    const ye = (py - geo.top) * geo.dpr;
    console.log(`expected x-range: ${x0.toFixed(0)}..${x1.toFixed(0)}, y ≈ ${ye.toFixed(0)} (± brush width)`);
    const dx = ((ink.cx - (x0 + x1) / 2) / geo.dpr);
    const dy = ((ink.cy - ye) / geo.dpr);
    console.log(`centroid offset vs pointer (CSS px): dx=${dx.toFixed(1)} dy=${dy.toFixed(1)}`);
  } else {
    console.log("NO STROKE FOUND");
  }
  await page.screenshot({ path: `/tmp/gpen-stroke-dpr${dpr}.png` });
} finally {
  await browser.close();
}