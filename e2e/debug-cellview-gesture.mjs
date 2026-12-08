/**
 * Debug: cell-view pan/zoom keeps the clip outline FIXED on screen while the
 * drawing moves. Enters a cell canvas, records the outline anchor's screen
 * position, alt-drags (pan) / alt-wheels (zoom), and asserts the anchor's
 * screen position is unchanged while cell.transform DID change.
 * Usage: node e2e/debug-cellview-gesture.mjs [url]
 */
import { chromium } from "playwright-core";
import { existsSync } from "node:fs";

const url = process.argv[2] ?? "http://localhost:5199/";
const exe = [
  process.env.GPEN_E2E_BROWSER,
  "/usr/bin/microsoft-edge", "/usr/bin/brave-browser", "/usr/bin/vivaldi-stable",
  "/usr/bin/google-chrome", "/usr/bin/chromium",
].filter(Boolean).find((b) => existsSync(b));
if (!exe) throw new Error("no browser");

// pageToCanvas mirror of the engine helper
const P2C = `(p, t) => {
  const sx = p.x / t.scale, sy = p.y / t.scale;
  const cos = Math.cos(-t.rotation), sin = Math.sin(-t.rotation);
  return { x: sx*cos - sy*sin + t.x, y: sx*sin + sy*cos + t.y };
}`;

const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
const failures = [];
const check = (n, ok, d = "") => { if (ok) console.log(`  PASS  ${n}`); else { failures.push(n); console.log(`  FAIL  ${n}${d ? " — " + d : ""}`); } };
try {
  const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage();
  page.on("pageerror", (e) => console.log("PAGE-ERR:", String(e).slice(0, 300)));
  await page.goto(url);
  await page.waitForSelector("#shelf h1");
  await page.click(".newbook");
  await page.fill(".modal input[type=text]", "Gesture debug");
  await page.click('[data-template="single"]');
  await page.click("[data-create]");
  await page.waitForSelector("#editor");
  await page.waitForFunction(() => !!window.__gpen);

  // enter the cell canvas
  await page.evaluate(() => { window.__gpen.editor.mode = "cells"; });
  await page.dblclick("#view", { position: { x: 20 + 0.35 * 800, y: 20 + 0.35 * 1100 } });
  await page.waitForFunction(() => window.__gpen.editor.surface.kind === "cell");
  await page.waitForTimeout(200);

  // outline anchor (cell centre, page space) -> canvas -> screen (CSS px)
  const anchorScreen = () => page.evaluate((p2cSrc) => {
    const p2c = eval(p2cSrc);
    const ed = window.__gpen.editor, view = window.__gpen.view;
    const s = ed.surface;
    const cell = ed.cellsOf(s.pageId).find((c) => c.id === s.cellId);
    const pts = cell.shape.points;
    const xs = pts.map((p) => p.x), ys = pts.map((p) => p.y);
    const b = { x: Math.min(...xs), y: Math.min(...ys), w: Math.abs(Math.max(...xs) - Math.min(...xs)), h: Math.abs(Math.max(...ys) - Math.min(...ys)) };
    const ref = { x: b.x + b.w / 2, y: b.y + b.h / 2 };
    const w = p2c(ref, cell.transform);
    return { sx: view.scale * w.x + view.ox, sy: view.scale * w.y + view.oy, t: { ...cell.transform }, v: { ox: view.ox, oy: view.oy, scale: view.scale } };
  }, P2C);

  const before = await anchorScreen();

  // alt-drag pan: pointerdown(alt) + moves + up, via synthetic events on the canvas
  await page.evaluate(() => {
    const canvas = document.getElementById("view");
    const r = canvas.getBoundingClientRect();
    const ev = (type, x, y, alt, buttons) => new PointerEvent(type, {
      pointerId: 77, pointerType: "mouse", isPrimary: true, button: 0, buttons,
      altKey: alt, clientX: r.left + x, clientY: r.top + y, bubbles: true, cancelable: true,
    });
    canvas.dispatchEvent(ev("pointerdown", 400, 300, true, 1));
    for (let i = 1; i <= 5; i++) canvas.dispatchEvent(ev("pointermove", 400 + i * 20, 300 + i * 10, true, 1));
    canvas.dispatchEvent(ev("pointerup", 500, 350, true, 0));
  });
  await page.waitForTimeout(150);
  const afterPan = await anchorScreen();
  check("pan changes cell.transform (the real op happened)",
    Math.abs(afterPan.t.x - before.t.x) > 1 || Math.abs(afterPan.t.y - before.t.y) > 1,
    JSON.stringify({ before: before.t, after: afterPan.t }));
  check("pan keeps the outline anchor FIXED on screen",
    Math.abs(afterPan.sx - before.sx) < 0.5 && Math.abs(afterPan.sy - before.sy) < 0.5,
    `before=(${before.sx.toFixed(1)},${before.sy.toFixed(1)}) after=(${afterPan.sx.toFixed(1)},${afterPan.sy.toFixed(1)})`);
  check("pan compensates the view (drawing moves under the fixed frame)",
    Math.abs(afterPan.v.ox - before.v.ox) > 1 || Math.abs(afterPan.v.oy - before.v.oy) > 1,
    JSON.stringify({ before: before.v, after: afterPan.v }));

  // alt-wheel zoom
  const box = await (await page.$("#view")).boundingBox();
  await page.mouse.move(box.x + 400, box.y + 300);
  await page.keyboard.down("Alt");
  await page.mouse.wheel(0, -240);
  await page.keyboard.up("Alt");
  await page.waitForTimeout(150);
  const afterZoom = await anchorScreen();
  check("zoom changes cell.transform.scale", Math.abs(afterZoom.t.scale - afterPan.t.scale) > 0.01,
    `${afterPan.t.scale} -> ${afterZoom.t.scale}`);
  check("zoom keeps the outline anchor FIXED on screen",
    Math.abs(afterZoom.sx - before.sx) < 0.5 && Math.abs(afterZoom.sy - before.sy) < 0.5,
    `before=(${before.sx.toFixed(1)},${before.sy.toFixed(1)}) after=(${afterZoom.sx.toFixed(1)},${afterZoom.sy.toFixed(1)})`);
  check("zoom keeps the outline the same on-screen SIZE (view.scale counter-compensates)",
    Math.abs(afterZoom.v.scale - before.v.scale) > 0.001,
    `${before.v.scale} -> ${afterZoom.v.scale}`);
} finally {
  await browser.close();
}
if (failures.length) { console.log(`FAILED: ${failures.length}`); process.exit(1); }
console.log("cell-view gesture debug: all checks passed");