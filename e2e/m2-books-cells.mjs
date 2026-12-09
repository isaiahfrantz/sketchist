/**
 * M2 E2E — bookshelf → book → page draw → clip-to-cells → cell designer →
 * cell view transform (+ rotation handle) → cell canvas edit → composite
 * back → border width/color UI → persistence.
 *
 * Coordinate conventions: all points below are CANVAS-LOCAL px (#view fills
 * #canvasWrap; client = canvas rect + local). The initial viewport is
 * scale 0.35, offset (20,20), so page (px,py) -> canvas (20+0.35px, 20+0.35py).
 * The "single panel" template cell spans page (96,132)-(1504,2068).
 *
 * The transform math oracle here is an INDEPENDENT reimplementation of the
 * engine's canvasToPage mapping (packages/engine/src/cells/geometry.ts, which
 * has its own unit tests) — that independence is the point of the check.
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
  console.log(`E2E browser: ${exe}`);
  const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
  try {
    const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const page = await context.newPage();
    await page.goto(url);
    await page.waitForSelector("#shelf h1");

    // ---------- helpers ----------
    const S = (px, py) => [20 + 0.35 * px, 20 + 0.35 * py]; // page -> canvas-local
    // getImageData is already canvas-local, so regions need no rect subtraction.
    const ink = (x0, y0, x1, y1) => page.evaluate(([x0, y0, x1, y1]) => {
      const canvas = document.getElementById("view");
      const dpr = window.devicePixelRatio || 1;
      const ctx = canvas.getContext("2d");
      const img = ctx.getImageData(
        Math.round(x0 * dpr), Math.round(y0 * dpr),
        Math.round((x1 - x0) * dpr), Math.round((y1 - y0) * dpr),
      ).data;
      let n = 0;
      for (let i = 0; i < img.length; i += 4) {
        // paper is #f4f1ea (244,241,234); anything clearly different is ink
        if (Math.abs(img[i] - 244) + Math.abs(img[i + 1] - 241) + Math.abs(img[i + 2] - 234) > 40) n++;
      }
      return n;
    }, [x0, y0, x1, y1]);

    const stroke = (pts) => page.evaluate((pts) => {
      const canvas = document.getElementById("view");
      const rect = canvas.getBoundingClientRect();
      const ev = (type, i, last) => new PointerEvent(type, {
        pointerId: 7, pointerType: "pen", isPrimary: true, button: 0,
        buttons: last ? 0 : 1, pressure: last ? 0 : 0.6,
        clientX: rect.left + pts[i][0], clientY: rect.top + pts[i][1],
        bubbles: true, cancelable: true,
      });
      canvas.dispatchEvent(ev("pointerdown", 0, false));
      for (let i = 1; i < pts.length; i++) canvas.dispatchEvent(ev("pointermove", i, false));
      canvas.dispatchEvent(ev("pointerup", pts.length - 1, true));
    }, pts);
    const line = (a, b, step = 8) => {
      const n = Math.max(2, Math.ceil(Math.hypot(b[0] - a[0], b[1] - a[1]) / step));
      return Array.from({ length: n + 1 }, (_, i) => [a[0] + ((b[0] - a[0]) * i) / n, a[1] + ((b[1] - a[1]) * i) / n]);
    };
    const tap = (x, y) => page.evaluate(([x, y]) => {
      const canvas = document.getElementById("view");
      const rect = canvas.getBoundingClientRect();
      const ev = (type, buttons) => new PointerEvent(type, {
        pointerId: 8, pointerType: "mouse", isPrimary: true, button: 0, buttons,
        pressure: 0, clientX: rect.left + x, clientY: rect.top + y,
        bubbles: true, cancelable: true,
      });
      canvas.dispatchEvent(ev("pointerdown", 1));
      canvas.dispatchEvent(ev("pointerup", 0));
    }, [x, y]);
    const clickButton = (text) => page.evaluate((t) => {
      const b = [...document.querySelectorAll("button")].find((x) => x.textContent.includes(t));
      if (!b) throw new Error(`button not found: ${t}`);
      b.click();
    }, text);
    const frame = () => page.evaluate(() => window.__gpen.drawFrame());
    const cellTransform = () => page.evaluate(() => {
      const ed = window.__gpen.editor;
      return { ...ed.cellsOf(ed.activePageId)[0].transform };
    });
    const cellCount = () => page.evaluate(() => {
      const ed = window.__gpen.editor;
      return ed.cellsOf(ed.activePageId).length;
    });
    const canvasOrigin = () => page.evaluate(() => {
      const r = document.getElementById("view").getBoundingClientRect();
      return [r.left, r.top];
    });
    const cellsJson = () => page.evaluate(() => {
      const ed = window.__gpen.editor;
      return JSON.parse(JSON.stringify(ed.cellsOf(ed.activePageId)));
    });
    /** pointer drag through canvas-local points (mouse); optional Shift for snapping */
    const dragMouse = (pts, shift = false, alt = false) => page.evaluate(([pts, shift, alt]) => {
      const canvas = document.getElementById("view");
      const rect = canvas.getBoundingClientRect();
      const ev = (type, i, last) => new PointerEvent(type, {
        pointerId: 31, pointerType: "mouse", isPrimary: true, button: 0,
        buttons: last ? 0 : 1, pressure: 0, shiftKey: shift, altKey: alt,
        clientX: rect.left + pts[i][0], clientY: rect.top + pts[i][1],
        bubbles: true, cancelable: true,
      });
      canvas.dispatchEvent(ev("pointerdown", 0, false));
      for (let i = 1; i < pts.length; i++) canvas.dispatchEvent(ev("pointermove", i, i === pts.length - 1));
      canvas.dispatchEvent(ev("pointerup", pts.length - 1, true));
    }, [pts, shift, alt]);
    /** screen position of the selected cell's rotate handle (null when none) */
    const handleScreen = () => page.evaluate(() => {
      const h = window.__gpen.cellRotateHandle?.();
      if (!h) return null;
      const v = window.__gpen.view;
      return [v.ox + h.x * v.scale, v.oy + h.y * v.scale];
    });
    /** count clearly-red pixels in a canvas-local region (border-color check) */
    const redPixels = (x0, y0, x1, y1) => page.evaluate(([x0, y0, x1, y1]) => {
      const canvas = document.getElementById("view");
      const dpr = window.devicePixelRatio || 1;
      const img = canvas.getContext("2d").getImageData(
        Math.round(x0 * dpr), Math.round(y0 * dpr),
        Math.round((x1 - x0) * dpr), Math.round((y1 - y0) * dpr),
      ).data;
      let n = 0;
      for (let i = 0; i < img.length; i += 4)
        if (img[i] > 150 && img[i + 1] < 110 && img[i + 2] < 110) n++;
      return n;
    }, [x0, y0, x1, y1]);

    // ---------- 1. bookshelf -> new book ----------
    check("bookshelf renders", (await page.textContent("#shelf h1")) === "GutterPen");
    await page.click(".newbook");
    await page.fill(".modal input[type=text]", "E2E Comics");
    await page.click('[data-template="single"]');
    await page.click("[data-create]");
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.evaluate(() => window.__gpen.viewReset());
    const bookId = await page.evaluate(() => location.hash.replace(/^#\/b\//, ""));
    check("book created and editor opens", bookId.length >= 8 && bookId !== "null", bookId);

    // ---------- 2. draw inside + outside the cell ----------
    await stroke(line(S(300, 300), S(400, 360)));   // inside the cell
    await stroke(line(S(700, 2150), S(900, 2150))); // below the cell (margin)
    await frame();
    const inkA1 = await ink(100, 100, 190, 175);
    const inkB1 = await ink(250, 755, 350, 788);
    check("ink visible inside cell", inkA1 > 50, `got ${inkA1}`);
    check("ink outside cell clipped from view", inkB1 === 0, `got ${inkB1}`);

    // clip is display-only: the page raster still holds both strokes
    const raster = await page.evaluate(() => {
      const g = window.__gpen.editor.surface.page.grid;
      const buf = new Uint8ClampedArray(1600 * 2200 * 4);
      g.copyTilesInto(buf, 1600);
      const count = (x0, y0, x1, y1) => {
        let n = 0;
        for (let y = y0; y < y1; y++) for (let x = x0; x < x1; x++)
          if (buf[(y * 1600 + x) * 4 + 3] > 0) n++;
        return n;
      };
      return { inside: count(250, 250, 450, 400), outside: count(650, 2100, 950, 2200) };
    });
    check("page raster keeps ink inside cell", raster.inside > 50, JSON.stringify(raster));
    check("page raster keeps ink outside cell (clip is display-only)", raster.outside > 50, JSON.stringify(raster));

    // ---------- 3. persistence: save -> reload -> restored ----------
    await page.evaluate(() => window.__gpen.editor.saveAll());
    await page.waitForTimeout(300);
    await page.reload();
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.evaluate(() => window.__gpen.viewReset());
    await frame(); await frame();
    const inkA2 = await ink(100, 100, 190, 175);
    const inkB2 = await ink(250, 755, 350, 788);
    check("ink restored identically after reload", inkA2 === inkA1, `${inkA1} -> ${inkA2}`);
    check("clip still applies after reload", inkB2 === 0, `got ${inkB2}`);

    // ---------- 4. cell designer: select + cell canvas + draw ----------
    await clickButton("Cells");
    await tap(...S(400, 400)); // select the template cell
    const sel1 = await page.evaluate(() => window.__gpen.editor.selectedCellId);
    check("cell selectable in cells mode", !!sel1);
    {
      const [ox, oy] = await canvasOrigin();
      const [x, y] = S(400, 400);
      await page.mouse.dblclick(ox + x, oy + y);
    }
    await page.waitForFunction(() => window.__gpen.editor.surface.kind === "cell");
    check("double-click opens the cell canvas", true);
    check("status shows CELL CANVAS", (await page.textContent("#status")).includes("CELL CANVAS"));

    await stroke(line([300, 200], [400, 260])); // canvas-local coords: cell-canvas space
    await frame();
    const inkE1 = await ink(300, 200, 400, 260);
    check("cell canvas ink renders", inkE1 > 50, `got ${inkE1}`);
    await page.evaluate(() => window.__gpen.editor.saveAll());
    await page.waitForTimeout(300);

    // ---------- 5. composite back through the cell (identity transform) ----------
    await clickButton("Back to page");
    await page.waitForFunction(() => window.__gpen.editor.surface.kind === "page");
    await frame(); await frame();
    const inkF = await ink(300, 200, 400, 260);
    check("cell canvas composite shows through the cell", inkF > 50, `got ${inkF}`);

    // ---------- 6. cell view transform: alt-drag pan + alt-wheel zoom ----------
    await clickButton("Cells");
    await tap(...S(400, 400));
    const t0 = await cellTransform();
    // alt-drag +35px right: content moves right => t.x -= 35/0.35 = 100 (scale 1, rot 0)
    await page.evaluate(() => {
      const canvas = document.getElementById("view");
      const rect = canvas.getBoundingClientRect();
      const ev = (type, x, buttons) => new PointerEvent(type, {
        pointerId: 9, pointerType: "mouse", isPrimary: true, button: 0, buttons,
        pressure: 0, clientX: rect.left + x, clientY: rect.top + 400,
        altKey: true, bubbles: true, cancelable: true,
      });
      canvas.dispatchEvent(ev("pointerdown", 300, 1));
      for (const x of [312, 324, 335]) canvas.dispatchEvent(ev("pointermove", x, 1));
      canvas.dispatchEvent(ev("pointerup", 335, 0));
    });
    const t1 = await cellTransform();
    check("alt-drag pans the cell view", Math.abs(t0.x - t1.x - 100) < 3 && Math.abs(t1.y - t0.y) < 0.01,
      `t0.x=${t0.x} t1.x=${t1.x}`);
    await page.evaluate(() => {
      const canvas = document.getElementById("view");
      const rect = canvas.getBoundingClientRect();
      canvas.dispatchEvent(new WheelEvent("wheel", {
        deltaY: -120, altKey: true, clientX: rect.left + 300, clientY: rect.top + 400,
        bubbles: true, cancelable: true,
      }));
    });
    const t2 = await cellTransform();
    const expectedScale = t1.scale * Math.exp(120 * 0.0015);
    check("alt-wheel zooms the cell view", Math.abs(t2.scale - expectedScale) < 0.01,
      `${t2.scale} vs ${expectedScale}`);
    // anchor check (independent oracle): the cell's center stays put while zooming
    const cp = [800, 1100]; // page-space center of the single-panel cell
    const unmap = (q, t) => { // page -> canvas (inverse of the engine's canvasToPage)
      const sx = q[0] / t.scale, sy = q[1] / t.scale;
      const c = Math.cos(-t.rotation), s = Math.sin(-t.rotation);
      return [sx * c - sy * s + t.x, sx * s + sy * c + t.y];
    };
    const p0 = unmap(cp, t1);
    const expectT2 = {
      x: p0[0] - (cp[0] * Math.cos(t1.rotation) + cp[1] * Math.sin(t1.rotation)) / t2.scale,
      y: p0[1] - (-cp[0] * Math.sin(t1.rotation) + cp[1] * Math.cos(t1.rotation)) / t2.scale,
    };
    check("zoom keeps the cell center anchored",
      Math.abs(t2.x - expectT2.x) < 0.5 && Math.abs(t2.y - expectT2.y) < 0.5,
      `got (${t2.x},${t2.y}) want (${expectT2.x.toFixed(2)},${expectT2.y.toFixed(2)})`);
    await frame(); await frame();
    const inkStill = await ink(60, 70, 540, 740);
    check("cell content still visible through the cell after transform", inkStill > 50, `got ${inkStill}`);

    // ---------- 7. new freehand cell by dragging empty space ----------
    await stroke(line([100, 760], [300, 775], 18)); // drag in the bottom margin
    const n2 = await cellCount();
    check("drag on empty space creates a freehand cell", n2 === 2, `cells=${n2}`);

    // ---------- 7b. vector undo (DESIGN §3.4): cells-mode edits undo ----------
    await page.keyboard.press("Control+z");
    await page.waitForTimeout(250);
    const nUndo = await cellCount();
    check("Ctrl+Z undoes the freehand cell (cells mode -> vector undo)", nUndo === 1, `cells=${nUndo}`);
    await page.keyboard.press("Control+Shift+z");
    await page.waitForTimeout(250);
    const nRedo = await cellCount();
    check("Ctrl+Shift+Z redoes it", nRedo === 2, `cells=${nRedo}`);
    await page.waitForTimeout(900); // let the debounced tile write settle before reloading

    // ---------- 8. persistence of cell canvas + transform ----------
    await page.evaluate(() => window.__gpen.editor.saveAll());
    await page.waitForTimeout(300);
    await page.reload();
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.evaluate(() => window.__gpen.viewReset());
    await frame(); await frame();
    // cell rasters load from OPFS async on the page view — poll until visible.
    // NOTE: the cell transform persisted as t2 (zoomed/panned), so the cell ink
    // is no longer at region E — measure the wider region the transformed ink
    // lands in (only the cell layer can put ink there; page stroke + borders
    // are outside it).
    const E2 = [280, 180, 540, 330];
    await page.waitForFunction((reg) => {
      const ctx = document.getElementById("view").getContext("2d");
      const img = ctx.getImageData(reg[0], reg[1], reg[2] - reg[0], reg[3] - reg[1]).data;
      let n = 0;
      for (let i = 0; i < img.length; i += 4)
        if (Math.abs(img[i] - 244) + Math.abs(img[i + 1] - 241) + Math.abs(img[i + 2] - 234) > 40) n++;
      return n > 50;
    }, E2, { timeout: 15000 }).catch(() => { /* measured below */ });
    await frame();
    const inkAfter = await ink(...E2);
    const tAfter = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      return ed.cellsOf(ed.activePageId)[0].transform;
    });
    check("cell canvas ink persists through reload", inkAfter > 50, `got ${inkAfter}`);
    check("cell transform persists through reload",
      Math.abs(tAfter.scale - t2.scale) < 0.01 && Math.abs(tAfter.x - t2.x) < 1,
      `${JSON.stringify(tAfter)} vs ${JSON.stringify(t2)}`);
    const inkA3 = await ink(100, 100, 190, 175);
    check("page ink still intact after all edits", inkA3 === inkA1, `${inkA1} -> ${inkA3}`);

    // ---------- 8b. M2 leftovers: border width/color UI + cell view ROTATION ----------
    await clickButton("Cells");
    await tap(...S(400, 400)); // the reload cleared the selection — re-select the template cell
    // border width + color controls update the model (separate undo steps: >800ms apart)
    await page.fill("[data-cell-border-width]", "14");
    await page.waitForTimeout(900); // end the vector-undo merge window
    await page.evaluate(() => {
      const el = document.querySelector("[data-cell-border-color]");
      const set = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, "value").set;
      set.call(el, "#ff0000");
      el.dispatchEvent(new Event("input", { bubbles: true }));
    });
    const borderNow = (await cellsJson())[0].border;
    check("border width + color controls update the cell",
      borderNow.width === 14 && borderNow.color.r === 255 && borderNow.color.g === 0 && borderNow.color.b === 0,
      JSON.stringify(borderNow));
    await frame();
    const redTop = await redPixels(100, 58, 500, 76); // band along the cell's top border
    check("red border renders", redTop > 20, `got ${redTop}`);
    // undo reverts the color edit only (width was committed as its own step)
    await page.evaluate(() => document.activeElement?.blur?.());
    await page.keyboard.press("Control+z");
    await page.waitForTimeout(250);
    const borderUndo = (await cellsJson())[0].border;
    check("Ctrl+Z undoes the border color edit (width kept)",
      borderUndo.width === 14 && borderUndo.color.r === 16,
      JSON.stringify(borderUndo));
    await page.keyboard.press("Control+Shift+z");
    await page.waitForTimeout(250);
    check("Ctrl+Shift+Z redoes it", (await cellsJson())[0].border.color.r === 255);
    // calligraphy style exposes the nib-angle control (degrees UI -> radians model)
    await page.selectOption("[data-cell-border-style]", "calligraphy");
    check("calligraphy style exposes the nib-angle control", await page.isVisible("[data-cell-nib-angle]"));
    await page.evaluate(() => {
      const el = document.querySelector("[data-cell-nib-angle]");
      const set = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, "value").set;
      set.call(el, "90");
      el.dispatchEvent(new Event("input", { bubbles: true }));
    });
    const nibNow = (await cellsJson())[0].border.nibAngle;
    check("nib angle control sets radians", nibNow !== undefined && Math.abs(nibNow - Math.PI / 2) < 0.01,
      String(nibNow));
    // rotate handle (§6.38f): ALT-drag turns the cell VIEW about its center
    // (~+90° here); a plain knob drag now rotates/scales the SHAPE instead
    const t3 = await cellTransform();
    const hp = await handleScreen();
    check("rotate handle visible for the selected cell", !!hp);
    if (hp) {
      const cps = S(cp[0], cp[1]); // screen position of the cell center
      const mid = [cps[0] - (hp[1] - cps[1]) * 0.6, cps[1] + (hp[1] - cps[1]) * 0.5];
      const end = [cps[0] - (hp[1] - cps[1]), cps[1] + (hp[0] - cps[0])]; // +90° about the center
      await dragMouse([hp, mid, end], false, true);
      const t4 = await cellTransform();
      check("rotate-handle drag turns the cell view ~+90°",
        Math.abs(t4.rotation - t3.rotation - Math.PI / 2) < 0.15,
        `Δ=${(t4.rotation - t3.rotation).toFixed(3)}`);
      // the canvas point shown at the cell center must stay there (anchor invariant)
      const p0 = unmap(cp, t3), p1 = unmap(cp, t4);
      check("rotation keeps the cell center anchored and the scale",
        Math.abs(t4.scale - t3.scale) < 0.01 &&
        Math.abs(p1[0] - p0[0]) < 0.5 && Math.abs(p1[1] - p0[1]) < 0.5,
        JSON.stringify({ p0, p1, s3: t3.scale, s4: t4.scale }));
    } else {
      check("rotate-handle drag turns the cell view ~+90°", false, "no handle");
      check("rotation keeps the cell center anchored and the scale", false, "no handle");
    }
    // border + rotation persist through reload
    await page.evaluate(() => window.__gpen.editor.saveAll());
    await page.waitForTimeout(300);
    await page.reload();
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.evaluate(() => window.__gpen.viewReset());
    const cellsR = await cellsJson();
    const bR = cellsR[0].border, tR = cellsR[0].transform;
    check("border width/color/style/nib persist through reload",
      bR.width === 14 && bR.color.r === 255 && bR.style === "calligraphy" &&
      Math.abs((bR.nibAngle ?? 0) - Math.PI / 2) < 0.01,
      JSON.stringify(bR));
    check("cell view rotation persists through reload",
      Math.abs(tR.rotation - (t3.rotation + Math.PI / 2)) < 0.15 && Math.abs(tR.scale - t3.scale) < 0.01,
      `${JSON.stringify(tR)} vs Δ+π/2 from ${JSON.stringify(t3)}`);

    // ---------- 8b. page binding: cells can't be dragged off the page ----------
    await page.evaluate(() => {
      const ed = window.__gpen.editor;
      ed.mode = "cells";
      // known shape: 400x400 rect at (200,200)
      const cells = ed.cellsOf(ed.activePageId);
      cells[0] = { ...cells[0], shape: { kind: "rect", points: [{ x: 200, y: 200 }, { x: 600, y: 600 }] } };
      ed.setCells(ed.activePageId, cells);
      ed.selectedCellId = cells[0].id;
    });
    // drag the cell body far past the bottom-right of the page
    await dragMouse([S(400, 400), S(1500, 1500), S(3000, 3000)]);
    const bound = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const c = ed.cellsOf(ed.activePageId)[0];
      const xs = c.shape.points.map((p) => p.x), ys = c.shape.points.map((p) => p.y);
      return { x0: Math.min(...xs), y0: Math.min(...ys), x1: Math.max(...xs), y1: Math.max(...ys) };
    });
    // content box is 64..1536 x 64..2136 (4% margin on 1600x2200)
    check("cell dragged off the page is clamped to the content area",
      Math.abs(bound.x1 - 1536) < 1 && Math.abs(bound.y1 - 2136) < 1 &&
      bound.x0 >= 63.99 && bound.y0 >= 63.99,
      JSON.stringify(bound));
    // freehand a new cell entirely inside the top margin band (page y < 64):
    // every point must be pulled back to the margin line
    await dragMouse([
      S(500, 30), S(540, 30), S(580, 30), S(620, 30), S(660, 30),
      S(700, 30), S(740, 30), S(780, 30), S(820, 30), S(860, 30), S(900, 30),
    ]);
    const marginCell = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const cells = ed.cellsOf(ed.activePageId);
      const c = cells[cells.length - 1];
      return { count: cells.length, minY: Math.min(...c.shape.points.map((p) => p.y)) };
    });
    check("freehand cell drawn in the margin is clamped inside the content area",
      marginCell.count === 3 && marginCell.minY >= 63.99,
      JSON.stringify(marginCell));

    // ---------- 9. drawings menu lists pages + cells; a cell row navigates (§6.38d) ----------
    const drawings = await page.evaluate(() =>
      [...document.querySelectorAll("#drawings button.open")].map((b) => b.textContent));
    check("drawings menu lists page + 3 cell rows", drawings.length === 4, JSON.stringify(drawings));
    const cellEntry = drawings.findIndex((d) => d.startsWith("cell "));
    if (cellEntry >= 0) {
      await page.evaluate((i) => document.querySelectorAll("#drawings button.open")[i].click(), cellEntry);
      await page.waitForTimeout(300);
      const nav = await page.evaluate(() => {
        const ed = window.__gpen.editor;
        return { kind: ed.surface.kind, mode: ed.mode, selected: !!ed.selectedCellId };
      });
      check("a cell row opens its page, selects the cell in cells mode",
        nav.kind === "page" && nav.mode === "cells" && nav.selected, JSON.stringify(nav));
    } else check("a cell row opens its page, selects the cell in cells mode", false, "no cell entry");
    // restore the deterministic test view — the centring above moved it and
    // section 10 clicks at fixed page coords
    await page.evaluate(() => window.__gpen.viewReset());
    await page.waitForTimeout(150);
    // ---------- 10. fill is clipped to the clicked cell (user request 2026-12-08) ----------
    // fresh page (no prior ink): one known rect cell; a fill seeded inside it
    // must paint the cell but never the margin bands around it.
    await page.evaluate(async () => {
      const ed = window.__gpen.editor;
      const id = await ed.addPage("blank");
      await ed.openPage(id);
      ed.mode = "draw";
      ed.setCells(id, [{
        id: "filltest", canvasDocId: "filltest-canvas",
        shape: { kind: "rect", points: [{ x: 200, y: 200 }, { x: 1000, y: 1200 }] },
        border: { style: "solid", width: 4, color: { r: 16, g: 16, b: 20 } },
        transform: { x: 0, y: 0, scale: 1, rotation: 0 },
        clipOverlying: true,
      }]);
      await ed.saveBook();
    });
    const marginCount = () => page.evaluate(() => {
      const buf = new Uint8ClampedArray(1600 * 2200 * 4);
      window.__gpen.editor.surface.page.grid.copyTilesInto(buf, 1600);
      let n = 0;
      for (let y = 0; y < 2200; y++)
        for (let x = 0; x < 1600; x++)
          // margin bands: outside the test cell's bounding box
          if ((x < 200 || x >= 1000 || y < 200 || y >= 1200) && buf[(y * 1600 + x) * 4 + 3] > 0) n++;
      return n;
    });
    const marginBefore = await marginCount();
    // the palette re-renders only on a React bump — clicking the Draw mode
    // button flushes the mode set inside the evaluate above (the tool grid
    // is draw-mode-only)
    await page.click("text=✏️ Draw");
    await page.click('[data-tool="core.fill"]');
    await page.evaluate(() => {
      const canvas = document.getElementById("view");
      const rect = canvas.getBoundingClientRect();
      const cx = 20 + 0.35 * 600, cy = 20 + 0.35 * 700; // page (600,700) — inside the cell
      const ev = (type, buttons) => new PointerEvent(type, {
        pointerId: 41, pointerType: "mouse", isPrimary: true, button: 0,
        buttons, pressure: buttons ? 0.5 : 0,
        clientX: rect.left + cx, clientY: rect.top + cy, bubbles: true, cancelable: true,
      });
      canvas.dispatchEvent(ev("pointerdown", 1));
      canvas.dispatchEvent(ev("pointerup", 0));
    });
    await frame();
    const fillRes = await page.evaluate(() => {
      const buf = new Uint8ClampedArray(1600 * 2200 * 4);
      window.__gpen.editor.surface.page.grid.copyTilesInto(buf, 1600);
      const i = (700 * 1600 + 600) * 4;
      return [buf[i], buf[i + 1], buf[i + 2], buf[i + 3]];
    });
    const marginAfter = await marginCount();
    check("fill paints inside the clicked cell",
      fillRes[0] === 120 && fillRes[1] === 180 && fillRes[2] === 230, JSON.stringify(fillRes));
    check("fill does NOT leak past the cell into the page margin",
      marginAfter === marginBefore, `${marginBefore} -> ${marginAfter}`);
  // ---------- BUG-13: page removal purges docs + drops undo entries ----------
  await page.waitForTimeout(900); // let any debounced OPFS write settle
  const bug13 = await page.evaluate(async () => {
    const ed = window.__gpen.editor;
    const store = window.__gpen.editor.store;
    const before = ed.book.pageOrder.length;
    let step = "commit";
    try {
      if (ed.book.pageOrder.length < 2) { step = "addpage"; await ed.addPage("blank"); }
      const p2 = ed.book.pageOrder[1];
      step = "commit";
      ed.commitVector(p2, "bug13", ed.snapshotScene(p2), { cells: [], objects: [] });
      step = "remove";
      await ed.removePage(p2);
      step = "undo";
      ed.undoVector(); // would resurrect a zombie page if entries survived
      step = "list";
      const orphan = p2 in ed.book.pages;
      const paths = (await store.list(""))
        .filter((p) => p.startsWith(`docs/${ed.book.meta.id}--${p2}`));
      const docsLeft = paths.length;
      return { orphan, docsLeft, paths, pages: ed.book.pageOrder.length, before };
    } catch (e) {
      return { err: String(e), step };
    }
  });
  check("removing a page purges its docs and drops its undo entries",
    !bug13.err && !bug13.orphan && bug13.docsLeft === 0 && bug13.pages === bug13.before - 1,
    JSON.stringify(bug13));

  } finally {
    await browser.close();
  }

  if (failures.length) throw new Error(`${failures.length} check(s) failed: ${failures.join("; ")}`);
  console.log("M2 E2E: all checks passed");
}