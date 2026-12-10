/**
 * Cell management E2E (§6.31): drawings-menu delete/duplicate/add-with-popup,
 * touch one-finger cell move (the tablet regression), gap line rendering
 * (gap=8 strokes the offset outline on the behind cell; gap=0 doesn't), and
 * z-order reorder. Runs against the production build via run.mjs.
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
  console.log(`Cells-manage E2E browser: ${exe}`);
  const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
  try {
    const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const page = await ctx.newPage();
    await page.goto(url);
    await page.waitForSelector("#shelf h1");
    await page.click(".newbook");
    await page.fill(".modal input[type=text]", "Cells Manage");
    await page.click('[data-template="single"]');
    await page.click("[data-create]");
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.evaluate(() => window.__gpen.viewReset());
    // §6.33: library default gap is 10 (was 0), editable + remembered + resettable
    check("default cell gap is 10", (await page.inputValue("[data-cell-gap]")) === "10");
    const cellCount = () => page.evaluate(() => window.__gpen.editor.cellsOf(window.__gpen.editor.activePageId).length);

    // ---------- 1. management buttons + tooltips on the drawings rows ----------
    const rowBtns = await page.evaluate(() => {
      const pick = (sel) => {
        const b = document.querySelector(sel);
        return b ? { title: b.getAttribute("title"), label: b.getAttribute("aria-label") } : null;
      };
      return {
        rows: document.querySelectorAll("#drawings .drawing-row").length,
        add: pick("[data-add-cell]"),
        del: pick("[data-cell-del]"),
        dup: pick("[data-cell-dup]"),
      };
    });
    check("drawings rows carry + on pages and −/dup on cells",
      rowBtns.rows >= 2 && !!rowBtns.add && !!rowBtns.del && !!rowBtns.dup, JSON.stringify(rowBtns));
    check("management buttons have tooltips (title) + accessible names",
      !!rowBtns.add?.title && !!rowBtns.del?.title && !!rowBtns.dup?.title
      && !!rowBtns.add?.label && !!rowBtns.del?.label && !!rowBtns.dup?.label,
      JSON.stringify(rowBtns));

    // ---------- 2. add-cell popup: stock shapes, custom dropdown, create link ----------
    await page.click("[data-add-cell]");
    await page.waitForSelector(".modal[aria-label='Add cell']");
    const popup = await page.evaluate(() => ({
      shapes: [...document.querySelectorAll("[data-add-shape]")].map((b) => b.getAttribute("data-add-shape")),
      custom: !!document.querySelector("[data-add-custom]"),
      goDisabled: document.querySelector("[data-add-custom-go]")?.disabled ?? true,
      create: !!document.querySelector("[data-add-custom-new]"),
    }));
    check("popup offers stock shapes + custom dropdown + create-custom link",
      popup.shapes.join(",") === "rect,ellipse,polygon,triangle,trapezoid" && popup.custom && popup.create
      && popup.goDisabled, JSON.stringify(popup));
    const n0 = await cellCount();
    await page.click("[data-add-shape='rect']");
    check("picking a stock shape adds + selects a cell",
      (await cellCount()) === n0 + 1
      && await page.evaluate(() => window.__gpen.editor.selectedCellId !== null));
    // the designer opens with the cell ready to place (§6.38c user report:
    // "created a cell but I can't select and move it" — in draw mode a drag
    // only paints, and the selection chrome never shows)
    check("adding a cell lands in cells mode",
      await page.evaluate(() => window.__gpen.editor.mode === "cells"));

    // ---------- 3. duplicate + delete ----------
    const n1 = await cellCount();
    await page.click("#drawings .drawing-row:last-child [data-cell-dup]");
    check("duplicate adds a cell", (await cellCount()) === n1 + 1);
    await page.click("#drawings .drawing-row:last-child [data-cell-del]");
    check("delete removes the last cell", (await cellCount()) === n1);

    // ---------- 4. touch: one finger on a cell moves it (tablet regression) ----------
    // a roomy single rect: the stock template cell spans the whole content box
    // and would clamp instantly (page-bound), masking the move
    await page.evaluate(() => {
      const ed = window.__gpen.editor;
      ed.setCells(ed.activePageId, [{
        id: "cell-t",
        shape: { kind: "rect", points: [{ x: 300, y: 300 }, { x: 700, y: 600 }] },
        border: { style: "solid", width: 4, color: { r: 57, g: 65, b: 78 }, nibAngle: Math.PI / 4 },
        transform: { x: 0, y: 0, scale: 1, rotation: 0 },
        clipOverlying: true, canvasDocId: "cell-t-canvas",
      }]);
      ed.mode = "cells";
    });
    const before = await page.evaluate(() => window.__gpen.editor.cellsOf(window.__gpen.editor.activePageId)[0].shape.points[0].x);
    await page.evaluate(() => {
      const canvas = document.getElementById("view");
      const rect = canvas.getBoundingClientRect();
      // viewReset mapping: page -> canvas-local is 20 + 0.35*p; grab the cell centre
      const sy = rect.top + 20 + 0.35 * 450;
      const sx = rect.left + 20 + 0.35 * 500;
      const ev = (type, x, last) => new PointerEvent(type, {
        pointerId: 9, pointerType: "touch", isPrimary: true, button: 0,
        buttons: last ? 0 : 1, pressure: last ? 0 : 0.5,
        clientX: x, clientY: sy, bubbles: true, cancelable: true,
      });
      canvas.dispatchEvent(ev("pointerdown", sx, false));
      canvas.dispatchEvent(ev("pointermove", sx + 35, false));
      canvas.dispatchEvent(ev("pointerup", sx + 35, true));
    });
    const after = await page.evaluate(() => window.__gpen.editor.cellsOf(window.__gpen.editor.activePageId)[0].shape.points[0].x);
    check("touch drag moves a cell (not a view pan)", Math.abs(after - before - 100) < 1,
      `dx=${after - before}`);

    // ---------- 4b. the wand must not block cell gestures (§6.38c) ----------
    // the page tool persists across modes: pick the wand in draw mode, go
    // back to the designer, and the cell must still move (before the fix the
    // magic intercept swallowed every pointerdown, cells mode or not)
    await page.click("text=✏️ Draw");
    await page.click('[data-tool="core.magic"]');
    await page.click("text=▦ Cells");
    const toolNow = await page.evaluate(() => window.__gpen.editor.surface.page.tool.id);
    const bx2 = await page.evaluate(() => window.__gpen.editor.cellsOf(window.__gpen.editor.activePageId)[0].shape.points[0].x);
    await page.evaluate(() => {
      const canvas = document.getElementById("view");
      const rect = canvas.getBoundingClientRect();
      // cell-t now spans (400,300)-(800,600): grab its centre (600,450)
      const sx = rect.left + 20 + 0.35 * 600;
      const sy = rect.top + 20 + 0.35 * 450;
      const ev = (type, x, last) => new PointerEvent(type, {
        pointerId: 11, pointerType: "touch", isPrimary: true, button: 0,
        buttons: last ? 0 : 1, pressure: last ? 0 : 0.5,
        clientX: x, clientY: sy, bubbles: true, cancelable: true,
      });
      canvas.dispatchEvent(ev("pointerdown", sx, false));
      canvas.dispatchEvent(ev("pointermove", sx + 35, false));
      canvas.dispatchEvent(ev("pointerup", sx + 35, true));
    });
    const ax2 = await page.evaluate(() => window.__gpen.editor.cellsOf(window.__gpen.editor.activePageId)[0].shape.points[0].x);
    check("the wand does not block moving a cell (tool persists across modes)",
      toolNow === "core.magic" && Math.abs(ax2 - bx2 - 100) < 1, `dx=${ax2 - bx2}`);

    // ---------- 4c. cell rows: just the number, and clicking navigates (§6.38d) ----------
    await page.click("#drawings .drawing-row:nth-child(2) button[data-drawing]");
    await page.waitForTimeout(300);
    const nav = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const c = ed.cellsOf(ed.activePageId).find((x) => x.id === ed.selectedCellId);
      const canvas = document.getElementById("view");
      const dpr = window.devicePixelRatio || 1;
      const mid = window.__gpen.screenToPage(canvas.width / dpr / 2, canvas.height / dpr / 2);
      return {
        mode: ed.mode,
        selected: ed.selectedCellId === "cell-t",
        cx: c ? (c.shape.points[0].x + c.shape.points[1].x) / 2 : null,
        cy: c ? (c.shape.points[0].y + c.shape.points[1].y) / 2 : null,
        mid,
        rowLabel: document.querySelector("#drawings .drawing-row:nth-child(2) button[data-drawing]")?.textContent,
      };
    });
    check("child cell rows show just the cell number", nav.rowLabel === "cell 1", String(nav.rowLabel));
    check("clicking a cell row selects it, enters cells mode and centres it",
      nav.selected && nav.mode === "cells"
      && Math.abs(nav.mid.x - nav.cx) < 6 && Math.abs(nav.mid.y - nav.cy) < 6,
      JSON.stringify(nav));
    // restore the deterministic test view — the centring above moved it and
    // the gap/z-order sections below scan canvas pixels at fixed coords
    await page.evaluate(() => window.__gpen.viewReset());
    await page.waitForTimeout(150);

    // ---------- 4d. visible corner handles resize; the orange handle rotates (§6.38e) ----------
    // cell-t spans (500,300)-(900,600) after the two +100 drags
    const dragPen = (pts, shift) => page.evaluate(([pts, shift]) => {
      const canvas = document.getElementById("view");
      const rect = canvas.getBoundingClientRect();
      const ev = (type, x, y, last) => new PointerEvent(type, {
        pointerId: 15, pointerType: "pen", isPrimary: true, button: 0,
        buttons: last ? 0 : 1, pressure: last ? 0 : 0.6, shiftKey: shift,
        clientX: rect.left + 20 + 0.35 * x, clientY: rect.top + 20 + 0.35 * y,
        bubbles: true, cancelable: true,
      });
      canvas.dispatchEvent(ev("pointerdown", pts[0][0], pts[0][1], false));
      for (let i = 1; i < pts.length; i++) canvas.dispatchEvent(ev("pointermove", pts[i][0], pts[i][1], false));
      canvas.dispatchEvent(ev("pointerup", pts[pts.length - 1][0], pts[pts.length - 1][1], true));
    }, [pts, shift]);
    // (a) grab the bottom-right corner (900,600) and pull +100/+100
    await dragPen([[900, 600], [1000, 700]], false);
    await page.waitForTimeout(150);
    const afterResize = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const c = ed.cellsOf(ed.activePageId).find((x) => x.id === "cell-t");
      return { x1: c.shape.points[1].x, y1: c.shape.points[1].y, kind: c.shape.kind };
    });
    check("dragging a corner handle resizes the cell",
      afterResize.kind === "rect"
      && Math.abs(afterResize.x1 - 1000) < 2 && Math.abs(afterResize.y1 - 700) < 2,
      JSON.stringify(afterResize));
    // (b) the multi-use knob (§6.38f): drag radially outward = grow. After
    // the corner resize cell-t is (500,300)-(1000,700), centre (750,500),
    // knob 102.86px above → pulling it up 100px scales by 402.86/302.86
    const kb2 = await page.evaluate(() => window.__gpen.cellRotateHandle("cell-t"));
    await dragPen([[kb2.x, kb2.y], [kb2.x, kb2.y - 100]], false);
    await page.waitForTimeout(150);
    const grown = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const c = ed.cellsOf(ed.activePageId).find((x) => x.id === "cell-t");
      return { kind: c.shape.kind, x1: c.shape.points[1].x, y1: c.shape.points[1].y };
    });
    check("the knob dragged outward grows the cell",
      grown.kind === "rect" && Math.abs(grown.x1 - 1082.5) < 4 && Math.abs(grown.y1 - 766) < 4,
      JSON.stringify(grown));
    // (c) the knob dragged sideways rotates the shape (rect → freehand
    // corners, centroid pinned to the pivot)
    const kb = await page.evaluate(() => window.__gpen.cellRotateHandle("cell-t"));
    await dragPen([[kb.x, kb.y], [kb.x - 200, kb.y]], false);
    await page.waitForTimeout(150);
    const rot = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const c = ed.cellsOf(ed.activePageId).find((x) => x.id === "cell-t");
      const xs = c.shape.points.map((p) => p.x), ys = c.shape.points.map((p) => p.y);
      return {
        kind: c.shape.kind, n: c.shape.points.length,
        cx: xs.reduce((a, v) => a + v, 0) / xs.length,
        cy: ys.reduce((a, v) => a + v, 0) / ys.length,
      };
    });
    check("the knob dragged sideways rotates the shape about its centre",
      rot.kind === "freehand" && rot.n === 4
      && Math.abs(rot.cx - 750) < 3 && Math.abs(rot.cy - 500) < 3,
      JSON.stringify(rot));
    // (d) seed a segment template for the popup's library
    await page.evaluate(() => window.__gpen.saveTemplate({
      id: "ctpl-e2e", name: "E2E zigzag",
      spec: { kind: "rect", segment: [{ x: 0, y: 0 }, { x: 20, y: 10 }, { x: 40, y: 0 }], repeats: 3, w: 200, h: 100 },
      createdAt: new Date().toISOString(),
    }));
    // (e) long-press the knob (450ms, no movement) opens the outline popup
    const knobPress = async () => {
      const kp = await page.evaluate(() => window.__gpen.cellRotateHandle("cell-t"));
      const dispatch = (type, buttons) => page.evaluate(([x, y, btns, type]) => {
        const canvas = document.getElementById("view");
        const rect = canvas.getBoundingClientRect();
        canvas.dispatchEvent(new PointerEvent(type, {
          pointerId: 17, pointerType: "pen", isPrimary: true, button: 0,
          buttons: btns, pressure: btns ? 0.6 : 0,
          clientX: rect.left + 20 + 0.35 * x, clientY: rect.top + 20 + 0.35 * y,
          bubbles: true, cancelable: true,
        }));
      }, [kp.x, kp.y, buttons, type]);
      await dispatch("pointerdown", 1);
      await page.waitForTimeout(650); // the 450ms long-press fires → popup
      await dispatch("pointerup", 0);
      await page.waitForTimeout(250);
    };
    await knobPress();
    check("long-press on the knob opens the cell-outline popup",
      (await page.locator("[data-cell-outline-popup]").count()) === 1);
    // (f0) the thickness preset radios land on the cell border
    await page.click("[data-outline-preset=thick]");
    await page.waitForTimeout(150);
    const presetW = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      return ed.cellsOf(ed.activePageId).find((c) => c.id === "cell-t").border.width;
    });
    check("popup preset radio sets the border width (thick = 20)", presetW === 20, String(presetW));
    // (f) thickness / pattern / texture land on the cell border
    await page.fill("[data-outline-width]", "12");
    await page.selectOption("[data-outline-style]", "dashed");
    await page.selectOption("[data-outline-texture]", "textured");
    await page.waitForTimeout(150);
    const bord = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const c = ed.cellsOf(ed.activePageId).find((x) => x.id === "cell-t");
      return { width: c.border.width, style: c.border.style, texture: c.border.texture === true };
    });
    check("the outline popup sets thickness, pattern and texture",
      bord.width === 12 && bord.style === "dashed" && bord.texture, JSON.stringify(bord));
    // (g) applying a saved segment template replaces the outline (4-edge
    // tiling: 4 sides × 3 repeats × 48 samples)
    await page.selectOption("[data-outline-template]", "ctpl-e2e");
    await page.click("[data-outline-apply]");
    await page.waitForTimeout(250);
    const tplShape = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const c = ed.cellsOf(ed.activePageId).find((x) => x.id === "cell-t");
      return { kind: c.shape.kind, n: c.shape.points.length };
    });
    check("applying a segment template replaces the cell outline",
      tplShape.kind === "freehand" && tplShape.n === 4 * 3 * 48, JSON.stringify(tplShape));
    // (h) "Draw new…" opens the builder in replace mode; Create fits the
    // sketched segment over the cell's existing box
    await knobPress();
    await page.click("[data-outline-draw]");
    await page.waitForSelector("[data-segment-canvas]");
    const segBox = await (await page.$("[data-segment-canvas]")).boundingBox();
    await page.mouse.move(segBox.x + 10, segBox.y + 30);
    await page.mouse.down();
    await page.mouse.move(segBox.x + 200, segBox.y + 90);
    await page.mouse.up();
    const preBbox = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const c = ed.cellsOf(ed.activePageId).find((x) => x.id === "cell-t");
      const xs = c.shape.points.map((p) => p.x), ys = c.shape.points.map((p) => p.y);
      return { x0: Math.min(...xs), y0: Math.min(...ys), x1: Math.max(...xs), y1: Math.max(...ys) };
    });
    await page.click("[data-create-cell]");
    await page.waitForSelector("[data-segment-canvas]", { state: "detached" });
    await page.waitForTimeout(250);
    const drew = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const cells = ed.cellsOf(ed.activePageId);
      const c = cells.find((x) => x.id === "cell-t");
      const xs = c.shape.points.map((p) => p.x), ys = c.shape.points.map((p) => p.y);
      return {
        count: cells.length, kind: c.shape.kind,
        x0: Math.min(...xs), y0: Math.min(...ys),
        x1: Math.max(...xs), y1: Math.max(...ys),
      };
    });
    check("Draw new… replaces the cell outline in place, fitted to its box",
      drew.count === 1 && drew.kind === "freehand"
      && Math.abs(drew.x0 - preBbox.x0) < 3 && Math.abs(drew.y0 - preBbox.y0) < 3
      && Math.abs(drew.x1 - preBbox.x1) < 3 && Math.abs(drew.y1 - preBbox.y1) < 3,
      JSON.stringify({ drew, preBbox }));

    // ---------- 5. gap line: offset outline stroked on the behind cell ----------
    await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const pid = ed.activePageId;
      const mk = (id, x, y, w, h) => ({
        id,
        shape: { kind: "rect", points: [{ x, y }, { x: x + w, y: y + h }] },
        border: { style: "solid", width: 4, color: { r: 57, g: 65, b: 78 }, nibAngle: Math.PI / 4 },
        transform: { x: 0, y: 0, scale: 1, rotation: 0 },
        clipOverlying: true, canvasDocId: id + "-canvas",
      });
      ed.setCells(pid, [mk("cell-back", 400, 500, 800, 600), mk("cell-front", 700, 700, 800, 600)]);
      ed.selectedCellId = null;
    });
    // dark-pixel count along the column through the line's solid core
    // (front edge 700 − gap 8 − half the behind width 2 = 690; sampled at
    // 689 so the probe lands inside the stroke, not its antialiased rim)
    const darkAt = (gap) => page.evaluate((g) => {
      const ed = window.__gpen.editor;
      ed.cellGap = g;
      // PERF-02: rendering is demand-driven — a direct cellGap write must
      // ask for a frame explicitly (the perpetual-loop era never needed this)
      window.__gpen.drawFrame();
      return new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => {
        const canvas = document.getElementById("view");
        const dpr = window.devicePixelRatio || 1;
        const ctx = canvas.getContext("2d");
        let n = 0;
        for (let y = 800; y <= 1200; y += 20) {
          const px = Math.round((20 + 0.35 * 689) * dpr);
          const py = Math.round((20 + 0.35 * y) * dpr);
          const d = ctx.getImageData(px, py, 1, 1).data;
          // "not paper" — robust to the line's antialiased edges
          if (Math.abs(d[0] - 244) + Math.abs(d[1] - 241) + Math.abs(d[2] - 234) > 40) n++;
        }
        resolve(n);
      })));
    }, gap);
    const gap8 = await darkAt(8);
    const gap0 = await darkAt(0);
    check("gap=8 strokes the offset outline on the behind cell", gap8 >= 15, `dark=${gap8}`);
    check("gap=0 leaves no offset line (shared-border case)", gap0 === 0, `dark=${gap0}`);
    // §6.38g: the line uses the BEHIND cell's border width and colour, and a
    // borderless behind cell draws none (the gap is removable)
    await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const cells = ed.cellsOf(ed.activePageId);
      cells[0] = { ...cells[0], border: { ...cells[0].border, width: 16, color: { r: 255, g: 0, b: 0 } } };
      ed.setCells(ed.activePageId, cells);
      ed.cellGap = 8;
      window.__gpen.drawFrame();
    });
    const redBand = () => page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => {
      const canvas = document.getElementById("view");
      const dpr = window.devicePixelRatio || 1;
      const ctx = canvas.getContext("2d");
      let n = 0;
      // the 16-wide red line spans x 676..692 at gap 8 (front edge 700)
      for (let x = 676; x <= 692; x += 2) {
        for (let y = 980; y <= 1020; y += 10) {
          const d = ctx.getImageData(Math.round((20 + 0.35 * x) * dpr), Math.round((20 + 0.35 * y) * dpr), 1, 1).data;
          if (d[0] > 150 && d[1] < 100 && d[2] < 100) n++;
        }
      }
      resolve(n);
    }))));
    const red16 = await redBand();
    check("the gap line uses the behind cell's border width and colour", red16 >= 4, `red=${red16}`);
    await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const cells = ed.cellsOf(ed.activePageId);
      cells[0] = { ...cells[0], border: { ...cells[0].border, style: "none" } };
      ed.setCells(ed.activePageId, cells);
      window.__gpen.drawFrame();
    });
    const redNone = await redBand();
    check("a borderless behind cell draws no gap line", redNone === 0, `red=${redNone}`);

    // ---------- 6. z-order reorder ----------
    // select the front cell through a real canvas tap (1350,1200 is inside the
    // front rect only), so the palette re-renders with the buttons enabled
    await page.evaluate(() => {
      const canvas = document.getElementById("view");
      const rect = canvas.getBoundingClientRect();
      const x = rect.left + 20 + 0.35 * 1350, y = rect.top + 20 + 0.35 * 1200;
      const ev = (type, buttons) => new PointerEvent(type, {
        pointerId: 11, pointerType: "mouse", isPrimary: true, button: 0, buttons,
        pressure: 0, clientX: x, clientY: y, bubbles: true, cancelable: true,
      });
      canvas.dispatchEvent(ev("pointerdown", 1));
      canvas.dispatchEvent(ev("pointerup", 0));
    });
    await page.click("[data-cell-back]");
    const order = await page.evaluate(() =>
      window.__gpen.editor.cellsOf(window.__gpen.editor.activePageId).map((c) => c.id));
    check("send-to-back moves the cell to the back of the paint order",
      order[0] === "cell-front" && order[1] === "cell-back", JSON.stringify(order));

    // ---------- 7. gap setting: remembered library-wide, resettable in config ----------
    await page.fill("[data-cell-gap]", "4");
    // alias the store: __gpen is a CanvasView hook and dies with the editor
    await page.evaluate(() => { window.__store = window.__gpen.editor.store; });
    // retry: the store write is async and OPFS createWritable truncates first
    const readCells = () => page.evaluate(async () => {
      for (let i = 0; i < 20; i++) {
        const raw = await window.__store.read("settings/cells.json");
        if (raw && raw.length) return JSON.parse(new TextDecoder().decode(raw));
        await new Promise((r) => setTimeout(r, 100));
      }
      return null;
    });
    const saved = await readCells();
    check("gap edit persists to settings/cells.json", saved?.gap === 4, JSON.stringify(saved));
    await page.evaluate(() => { location.hash = "/settings"; });
    await page.waitForSelector("[data-prefs-tabs]");
    await page.click("[data-tab=shortcuts]");
    await page.waitForSelector("[data-cells-gap]");
    check("config page shows the stored gap", (await page.inputValue("[data-cells-gap]")) === "4");
    await page.click("[data-cells-gap-reset]");
    // poll for the reset value: the old file is non-empty, so a single read
    // would just race the write and return stale content
    const saved2 = await page.evaluate(async () => {
      let last = null;
      for (let i = 0; i < 20; i++) {
        const raw = await window.__store.read("settings/cells.json");
        last = raw && raw.length ? JSON.parse(new TextDecoder().decode(raw)) : null;
        if (last?.gap === 10) return last;
        await new Promise((r) => setTimeout(r, 100));
      }
      return last;
    });
    check("config page resets gap to default 10",
      saved2?.gap === 10 && (await page.inputValue("[data-cells-gap]")) === "10", JSON.stringify(saved2));
  // ---------- 8. §6.38h: long-press a page thumb / Add page = template popup ----------
  await page.goBack(); // section 7 pushed #/settings onto the hash history
  await page.waitForSelector("#editor", { timeout: 8000 });
  const lp = async (sel) => {
    const box = await (await page.$(sel)).boundingBox();
    await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
    await page.mouse.down();
    await page.waitForTimeout(600); // the 450ms long-press fires
    await page.mouse.up();
    await page.waitForTimeout(200);
  };
  await lp("#thumbs button");
  check("long-press on Add page opens the template popup",
    (await page.locator("[data-page-template-popup]").count()) === 1);
  await page.click('[data-page-template="grid-3x3"]');
  await page.waitForTimeout(300);
  const pg = await page.evaluate(() => {
    const ed = window.__gpen.editor;
    return { pages: ed.book.pageOrder.length, cells: ed.cellsOf(ed.activePageId).length };
  });
  check("a templated page is created from the popup",
    pg.pages === 2 && pg.cells === 9, JSON.stringify(pg));
  await lp("#thumbs .thumb:nth-child(2)");
  await page.click('[data-page-template="grid-2"]');
  await page.waitForTimeout(300);
  const pg2 = await page.evaluate(() =>
    window.__gpen.editor.cellsOf(window.__gpen.editor.activePageId).length);
  check("long-press on a thumb re-templates that page", pg2 === 2, `cells=${pg2}`);
  await ctx.close();
  } finally {
    await browser.close();
  }
  if (failures.length) throw new Error(`${failures.length} check(s) failed: ${failures.join("; ")}`);
  console.log("Cells-manage E2E: all checks passed");
}
