/**
 * Cell-view E2E (DESIGN §3.1): the cell canvas shows a grey dashed outline of
 * the cell's clip window (what shows through the cell / what gets clipped),
 * and pan/zoom move the DRAWING while the outline stays fixed on screen.
 * Runs against the production build via run.mjs.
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

// pageToCanvas mirror of the engine helper (for the outline-anchor math)
const P2C = `(p, t) => {
  const sx = p.x / t.scale, sy = p.y / t.scale;
  const cos = Math.cos(-t.rotation), sin = Math.sin(-t.rotation);
  return { x: sx*cos - sy*sin + t.x, y: sx*sin + sy*cos + t.y };
}`;

export async function runSpec({ url }) {
  failures.length = 0;
  const exe = BROWSER_CANDIDATES.find((b) => existsSync(b));
  if (!exe) throw new Error("no Chromium-family browser found (set GPEN_E2E_BROWSER)");
  console.log(`Cell-view E2E browser: ${exe}`);
  const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
  try {
    const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const page = await context.newPage();
    await page.goto(url);
    await page.waitForSelector("#shelf h1");
    await page.click(".newbook");
    await page.fill(".modal input[type=text]", "Cell view");
    await page.click('[data-template="single"]');
    await page.click("[data-create]");
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.evaluate(() => window.__gpen.viewReset());

    // count grey dashed-outline pixels (the clip window is the only grey thing)
    const greyPixels = () => page.evaluate(() => {
      const c = document.getElementById("view");
      const d = c.getContext("2d").getImageData(0, 0, c.width, c.height).data;
      let grey = 0;
      for (let i = 0; i < d.length; i += 4) {
        const r = d[i], g = d[i + 1], b = d[i + 2];
        const avg = (r + g + b) / 3, spread = Math.max(r, g, b) - Math.min(r, g, b);
        if (spread < 30 && avg > 110 && avg < 180) grey++;
      }
      return grey;
    });
    // outline anchor (cell centre, page space) -> canvas -> screen (CSS px)
    const anchor = () => page.evaluate((p2cSrc) => {
      const p2c = eval(p2cSrc);
      const ed = window.__gpen.editor, view = window.__gpen.view;
      const s = ed.surface;
      const cell = ed.cellsOf(s.pageId).find((c) => c.id === s.cellId);
      const xs = cell.shape.points.map((p) => p.x), ys = cell.shape.points.map((p) => p.y);
      const b = { x: Math.min(...xs), y: Math.min(...ys), w: Math.abs(Math.max(...xs) - Math.min(...xs)), h: Math.abs(Math.max(...ys) - Math.min(...ys)) };
      const w = p2c({ x: b.x + b.w / 2, y: b.y + b.h / 2 }, cell.transform);
      return { sx: view.scale * w.x + view.ox, sy: view.scale * w.y + view.oy, t: { ...cell.transform }, v: { ox: view.ox, oy: view.oy, scale: view.scale } };
    }, P2C);

    // ---------- 1. enter the cell canvas -> clip outline appears ----------
    // (the cell view draws no dark cell borders, so any mid-grey here is the
    //  dashed clip-window outline; the page view's border AA is not comparable)
    await page.evaluate(() => { window.__gpen.editor.mode = "cells"; });
    await page.dblclick("#view", { position: { x: 20 + 0.35 * 800, y: 20 + 0.35 * 1100 } });
    await page.waitForFunction(() => window.__gpen.editor.surface.kind === "cell");
    await page.waitForTimeout(250);
    const cellGrey = await greyPixels();
    check("cell view: grey dashed clip outline is drawn", cellGrey > 200, `grey=${cellGrey}`);

    const before = await anchor();

    // ---------- 2. alt-drag pan: transform changes, outline stays fixed ----------
    await page.evaluate(() => {
      const canvas = document.getElementById("view");
      const r = canvas.getBoundingClientRect();
      const ev = (type, x, y, buttons) => new PointerEvent(type, {
        pointerId: 77, pointerType: "mouse", isPrimary: true, button: 0, buttons,
        altKey: true, clientX: r.left + x, clientY: r.top + y, bubbles: true, cancelable: true,
      });
      canvas.dispatchEvent(ev("pointerdown", 400, 300, 1));
      for (let i = 1; i <= 5; i++) canvas.dispatchEvent(ev("pointermove", 400 + i * 20, 300 + i * 10, 1));
      canvas.dispatchEvent(ev("pointerup", 500, 350, 0));
    });
    await page.waitForTimeout(150);
    const afterPan = await anchor();
    check("pan changes cell.transform (repositions the drawing vs the cell)",
      Math.abs(afterPan.t.x - before.t.x) > 1 || Math.abs(afterPan.t.y - before.t.y) > 1,
      JSON.stringify({ before: before.t, after: afterPan.t }));
    check("pan keeps the clip outline FIXED on screen",
      Math.abs(afterPan.sx - before.sx) < 0.5 && Math.abs(afterPan.sy - before.sy) < 0.5,
      `(${before.sx.toFixed(1)},${before.sy.toFixed(1)}) -> (${afterPan.sx.toFixed(1)},${afterPan.sy.toFixed(1)})`);
    check("pan compensates the view (drawing slides under the fixed frame)",
      Math.abs(afterPan.v.ox - before.v.ox) > 1 || Math.abs(afterPan.v.oy - before.v.oy) > 1,
      JSON.stringify({ before: before.v, after: afterPan.v }));

    // ---------- 3. alt-wheel zoom: scale changes, outline stays fixed + same size ----------
    const box = await (await page.$("#view")).boundingBox();
    await page.mouse.move(box.x + 400, box.y + 300);
    await page.keyboard.down("Alt");
    await page.mouse.wheel(0, -240);
    await page.keyboard.up("Alt");
    await page.waitForTimeout(150);
    const afterZoom = await anchor();
    check("zoom changes cell.transform.scale", Math.abs(afterZoom.t.scale - afterPan.t.scale) > 0.01,
      `${afterPan.t.scale} -> ${afterZoom.t.scale}`);
    check("zoom keeps the clip outline FIXED on screen",
      Math.abs(afterZoom.sx - before.sx) < 0.5 && Math.abs(afterZoom.sy - before.sy) < 0.5,
      `(${before.sx.toFixed(1)},${before.sy.toFixed(1)}) -> (${afterZoom.sx.toFixed(1)},${afterZoom.sy.toFixed(1)})`);
    check("zoom keeps the outline the same on-screen size (view counter-scales)",
      Math.abs(afterZoom.v.scale - before.v.scale) > 0.001,
      `${before.v.scale} -> ${afterZoom.v.scale}`);
    const postGrey = await greyPixels();
    check("cell view still shows the outline after gestures", postGrey > 200, `grey=${postGrey}`);
  } finally {
    await browser.close();
  }

  if (failures.length) throw new Error(`${failures.length} check(s) failed: ${failures.join("; ")}`);
  console.log("Cell-view E2E: all checks passed");
}