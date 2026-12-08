/**
 * Debug cell-view sync: draw in a cell canvas, return to the page, check the
 * ink shows through the cell; then draw on the page and re-enter the cell.
 * Usage: node e2e/debug-cellview.mjs [url]
 */
import { chromium } from "playwright-core";
import { existsSync } from "node:fs";

const url = process.argv[2] ?? "http://localhost:5199/";
const exe = [
  process.env.GPEN_E2E_BROWSER,
  "/usr/bin/microsoft-edge", "/usr/bin/brave-browser", "/usr/bin/vivaldi-stable",
  "/usr/bin/google-chrome", "/usr/bin/chromium",
].filter(Boolean).find((b) => existsSync(b));

const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
try {
  const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage();
  page.on("pageerror", (e) => console.log("PAGE-ERR:", String(e).slice(0, 300)));
  await page.goto(url);
  await page.waitForSelector("#shelf h1");
  await page.click(".newbook");
  await page.fill(".modal input[type=text]", "Cellview debug");
  await page.click('[data-template="single"]');
  await page.click("[data-create]");
  await page.waitForSelector("#editor");
  await page.waitForFunction(() => !!window.__gpen);
  await page.waitForTimeout(400);

  const stroke = (x0, y0, x1, y1) => page.evaluate(([x0, y0, x1, y1]) => {
    const canvas = document.getElementById("view");
    const rect = canvas.getBoundingClientRect();
    const ev = (type, x, y, buttons) => new PointerEvent(type, {
      pointerId: 51, pointerType: "pen", isPrimary: true, button: 0,
      buttons, pressure: buttons ? 0.6 : 0,
      clientX: rect.left + x, clientY: rect.top + y, bubbles: true, cancelable: true,
    });
    canvas.dispatchEvent(ev("pointerdown", x0, y0, 1));
    const steps = 12;
    for (let i = 1; i <= steps; i++)
      canvas.dispatchEvent(ev("pointermove", x0 + (x1 - x0) * i / steps, y0 + (y1 - y0) * i / steps, 1));
    canvas.dispatchEvent(ev("pointerup", x1, y1, 0));
  }, [x0, y0, x1, y1]);
  // page px -> canvas-local (view = 0.35 scale, 20,20 origin)
  const S = (px, py) => [20 + 0.35 * px, 20 + 0.35 * py];
  const countInk = (x0, y0, x1, y1) => page.evaluate(([x0, y0, x1, y1]) => {
    const c = document.getElementById("view");
    const dpr = window.devicePixelRatio || 1;
    const d = c.getContext("2d").getImageData(
      Math.round(x0 * dpr), Math.round(y0 * dpr),
      Math.round((x1 - x0) * dpr), Math.round((y1 - y0) * dpr)).data;
    let n = 0;
    for (let i = 0; i < d.length; i += 4)
      if (Math.abs(d[i] - 244) + Math.abs(d[i + 1] - 241) + Math.abs(d[i + 2] - 234) > 40) n++;
    return n;
  }, [x0, y0, x1, y1]);

  // 1. enter the cell canvas (cells mode, then double-click inside the cell)
  await page.evaluate(() => { window.__gpen.editor.mode = "cells"; });
  const [cx, cy] = S(800, 1100);
  await page.dblclick("#view", { position: { x: cx, y: cy } });
  await page.waitForFunction(() => window.__gpen.editor.surface.kind === "cell");
  console.log("entered cell canvas");

  // 2. draw in the cell canvas (cell-canvas space = canvas-local direct)
  await stroke(300, 300, 900, 900);
  await page.waitForTimeout(300);
  const cellInk = await countInk(80, 80, 400, 400);
  console.log("ink visible in cell canvas view:", cellInk);

  // 3. back to the page; is the cell canvas ink visible through the cell?
  await page.click("#toolbar button"); // ← Back to page
  await page.waitForFunction(() => window.__gpen.editor.surface.kind === "page");
  await page.waitForTimeout(500);
  // cell spans page (96,132)-(1504,2068) -> canvas region ~ (53,66)-(546,744)
  const throughCell = await countInk(60, 70, 540, 740);
  console.log("ink visible through the cell on the page:", throughCell);
  console.log(throughCell > 50 ? "PASS: cell ink shows on page" : "FAIL: cell ink MISSING on page");

  // 3b. persistence: reload and re-check (cell raster must come back from store)
  await page.evaluate(() => window.__gpen.editor.saveAll());
  await page.waitForTimeout(400);
  await page.reload();
  await page.waitForSelector("#editor");
  await page.waitForFunction(() => !!window.__gpen);
  await page.waitForTimeout(800);
  const afterReload = await countInk(60, 70, 540, 740);
  console.log("cell ink through the cell after reload:", afterReload);
  console.log(afterReload > 50 ? "PASS: persists across reload" : "FAIL: LOST after reload");

  // 3c. draw on the page INSIDE the cell region; visible on page? (clip preview)
  await page.evaluate(() => { window.__gpen.editor.mode = "draw"; });
  const [ax, ay] = S(400, 500), [bx, by] = S(1200, 520);
  await stroke(ax, ay, bx, by);
  await page.waitForTimeout(300);
  const pageInk = await countInk(Math.min(ax, bx) - 5, Math.min(ay, by) - 5, Math.max(ax, bx) + 5, Math.max(ay, by) + 5);
  console.log("page ink drawn inside the cell region, visible on page:", pageInk);
  await page.screenshot({ path: "/tmp/gpen-cellview.png" });
} finally {
  await browser.close();
}