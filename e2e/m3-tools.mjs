/**
 * M3 E2E — tool packs & stamp maker: registry-driven toolbar (10 core tools),
 * spray/ribbon/textured renderers draw real ink, the stamp editor saves a user
 * stamp that the stamp tool then paints with, and a .gtoolkit pack imports and
 * adds a working tool.
 *
 * Canvas-local coordinates; initial view = scale 0.35, offset (20,20).
 */
import { chromium } from "playwright-core";
import { existsSync, writeFileSync, mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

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
  console.log(`M3 E2E browser: ${exe}`);
  const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
  try {
    const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const page = await context.newPage();
    await page.goto(url);
    await page.waitForSelector("#shelf h1");

    // ---------- helpers ----------
    const S = (px, py) => [20 + 0.35 * px, 20 + 0.35 * py];
    const ink = (x0, y0, x1, y1) => page.evaluate(([x0, y0, x1, y1]) => {
      const canvas = document.getElementById("view");
      const dpr = window.devicePixelRatio || 1;
      const img = canvas.getContext("2d").getImageData(
        Math.round(x0 * dpr), Math.round(y0 * dpr),
        Math.round((x1 - x0) * dpr), Math.round((y1 - y0) * dpr),
      ).data;
      let n = 0;
      for (let i = 0; i < img.length; i += 4)
        if (Math.abs(img[i] - 244) + Math.abs(img[i + 1] - 241) + Math.abs(img[i + 2] - 234) > 40) n++;
      return n;
    }, [x0, y0, x1, y1]);
    const redInk = (x0, y0, x1, y1) => page.evaluate(([x0, y0, x1, y1]) => {
      const canvas = document.getElementById("view");
      const dpr = window.devicePixelRatio || 1;
      const img = canvas.getContext("2d").getImageData(
        Math.round(x0 * dpr), Math.round(y0 * dpr),
        Math.round((x1 - x0) * dpr), Math.round((y1 - y0) * dpr),
      ).data;
      let n = 0;
      for (let i = 0; i < img.length; i += 4)
        if (img[i] > 140 && img[i + 1] < 110 && img[i + 2] < 110) n++;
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
    const clickButton = (text) => page.evaluate((t) => {
      const b = [...document.querySelectorAll("button")].find((x) => x.textContent.includes(t));
      if (!b) throw new Error(`button not found: ${t}`);
      b.click();
    }, text);
    const pickTool = (id) => page.click(`[data-tool="${id}"]`);
    const frame = () => page.evaluate(() => window.__gpen.drawFrame());

    // ---------- setup: book ----------
    await page.click(".newbook");
    await page.fill(".modal input[type=text]", "M3 Tools");
    await page.click('[data-template="single"]');
    await page.click("[data-create]");
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.evaluate(() => window.__gpen.viewReset());

    // ---------- 1. toolbar shows the full M3 core pack ----------
    const toolIds = await page.evaluate(() =>
      [...document.querySelectorAll("[data-tool]")].map((b) => b.getAttribute("data-tool")));
    for (const id of ["core.pen", "core.pencil", "core.brush", "core.eraser", "core.fill",
      "core.pastel", "core.chalk", "core.flatbrush", "core.airbrush", "core.stamp"])
      check(`toolbar has ${id}`, toolIds.includes(id), JSON.stringify(toolIds));

    // ---------- 2. airbrush (spray) ----------
    await pickTool("core.airbrush");
    await stroke(line(S(250, 300), S(450, 300)));
    await frame();
    const sprayInk = await ink(80, 100, 210, 150);
    check("airbrush sprays visible ink", sprayInk > 30, `got ${sprayInk}`);

    // ---------- 3. pastel (textured grain) ----------
    await pickTool("core.pastel");
    await stroke(line(S(250, 500), S(450, 500)));
    await frame();
    const pastelInk = await ink(80, 170, 210, 220);
    check("pastel lays grainy ink", pastelInk > 30, `got ${pastelInk}`);

    // ---------- 4. flat brush (ribbon) ----------
    await pickTool("core.flatbrush");
    await stroke(line(S(250, 700), S(450, 700)));
    await frame();
    const ribbonInk = await ink(80, 240, 210, 290);
    check("flat brush lays ribbon ink", ribbonInk > 30, `got ${ribbonInk}`);
    // ---------- 5. stamp tool: picker + editor ----------
    await pickTool("core.stamp");
    check("stamp picker appears for the stamp tool",
      (await page.locator("[data-stamp-picker]").count()) === 1);
    await page.click("[data-new-stamp]");
    await page.waitForSelector(".modal canvas");
    // draw a solid-ish blob on the 160x160 scratch canvas
    await page.evaluate(() => {
      const canvas = document.querySelector(".modal canvas");
      const rect = canvas.getBoundingClientRect();
      const ev = (type, x, y, last) => new PointerEvent(type, {
        pointerId: 11, pointerType: "pen", isPrimary: true, button: 0,
        buttons: last ? 0 : 1, pressure: last ? 0 : 0.8,
        clientX: rect.left + x, clientY: rect.top + y,
        bubbles: true, cancelable: true,
      });
      // several overlapping strokes => a filled blob after auto-trim
      for (const [y0, y1] of [[40, 120], [60, 100], [80, 80]]) {
        canvas.dispatchEvent(ev("pointerdown", 40, y0, false));
        for (let x = 50; x <= 120; x += 10) canvas.dispatchEvent(ev("pointermove", x, y0 + (y1 - y0) * ((x - 40) / 80), false));
        canvas.dispatchEvent(ev("pointerup", 120, y1, true));
      }
    });
    await page.fill(".modal input[type=text]", "E2E Blob");
    await page.click("[data-save-stamp]");
    await page.waitForSelector(".modal canvas", { state: "detached" });
    check("stamp editor saves and closes", true);
    const stampOptions = await page.evaluate(() =>
      [...document.querySelectorAll("[data-stamp-picker] option")].map((o) => o.textContent));
    check("saved stamp shows in the picker", stampOptions.includes("E2E Blob"), JSON.stringify(stampOptions));
    // REGRESSION (user bug 2026-12-08): saving a stamp must auto-apply it —
    // no manual picker interaction — or the tool keeps stamping fallback dots.
    const autoApply = await page.evaluate(() => {
      const sel = document.querySelector("[data-stamp-picker]");
      const m = window.__gpen.editor.surface.page.stampMask;
      return { value: sel?.value ?? "", hasMask: !!m, mask: m ? { w: m.width, h: m.height } : null };
    });
    check("newly saved stamp auto-applies without re-selecting (mask set, picker preselected)",
      autoApply.hasMask && autoApply.value !== "" && autoApply.mask.w > 0,
      JSON.stringify(autoApply));
    await page.selectOption("[data-stamp-picker]", { label: "E2E Blob" });
    // paint with the stamp
    await stroke(line(S(700, 500), S(900, 500), 20)); // spaced dabs = distinct stamp marks
    await frame();
    const stampInk = await ink(240, 170, 360, 220);
    check("stamp tool paints the user stamp", stampInk > 30, `got ${stampInk}`);

    // ---------- 6. stamp persists across reload ----------
    await page.evaluate(() => window.__gpen.editor.saveAll());
    await page.waitForTimeout(300);
    await page.reload();
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.evaluate(() => window.__gpen.viewReset());
    await pickTool("core.stamp");
    await page.waitForFunction(() =>
      [...document.querySelectorAll("[data-stamp-picker] option")].some((o) => o.textContent === "E2E Blob"),
      { timeout: 5000 });
    check("stamp library persists across reload", true);
    await page.selectOption("[data-stamp-picker]", { label: "E2E Blob" });

    // ---------- 7. .gtoolkit pack import adds a working tool ----------
    // build a test pack with fflate from the engine package's node_modules
    const require = createRequire(fileURLToPath(new URL("../packages/engine/package.json", import.meta.url)));
    const { zipSync } = require("fflate");
    const manifest = {
      id: "e2epack", name: "E2E Pack", version: 1,
      tools: [{ id: "e2epack.marker", name: "E2E Marker", renderer: "solid", color: { r: 200, g: 40, b: 40 }, baseSize: 6, spacing: 0.15 }],
    };
    const zip = zipSync({ "manifest.json": new TextEncoder().encode(JSON.stringify(manifest)) }, { level: 6 });
    const dir = mkdtempSync(path.join(tmpdir(), "gpen-e2e-"));
    const packPath = path.join(dir, "e2epack.gtoolkit");
    writeFileSync(packPath, zip);
    await page.click("[data-packs]");
    await page.waitForSelector("[data-import-pack]", { state: "attached" });
    await page.setInputFiles("[data-import-pack]", packPath);
    await page.waitForSelector('[data-tool="e2epack.marker"]', { timeout: 5000 });
    check("imported pack adds its tool to the toolbar", true);
    await page.keyboard.press("Escape"); // close packs modal
    await pickTool("e2epack.marker");
    await stroke(line(S(1100, 900), S(1300, 900)));
    await frame();
    const markerRed = await redInk(380, 310, 500, 360);
    check("imported tool paints with its pack color", markerRed > 30, `got ${markerRed}`);

    // undo/redo still works with registry tools
    await page.evaluate(() => { window.__gpen.editor.surface.page.undo(); window.__gpen.drawFrame(); });
    const afterUndo = await redInk(380, 310, 500, 360);
    check("undo removes the imported-tool stroke", afterUndo === 0, `got ${afterUndo}`);
    await page.evaluate(() => { window.__gpen.editor.surface.page.redo(); window.__gpen.drawFrame(); });
    const afterRedo = await redInk(380, 310, 500, 360);
    check("redo restores it", afterRedo > 30, `got ${afterRedo}`);

    // ---------- 8a. icon tool grid + slide-out panel (§6.32) ----------
    const grid = await page.evaluate(() => {
      const btns = [...document.querySelectorAll("#tool-palette .tool-grid [data-tool]")];
      return {
        n: btns.length,
        icons: btns.every((b) => !!b.querySelector("svg") && b.textContent.trim() === ""),
        square: btns.every((b) => { const r = b.getBoundingClientRect(); return r.width > 0 && r.width === r.height; }),
      };
    });
    check("tool buttons are square icon buttons (no words)", grid.n >= 10 && grid.icons && grid.square, JSON.stringify(grid));
    await page.click("[data-tool-tab]");
    await page.waitForFunction(() =>
      document.querySelector("[data-tool-options-panel]")?.getAttribute("data-open") === "true");
    check("edge tab slides the options panel open", true);
    await page.click("[data-tool-options-close]");
    await page.waitForFunction(() =>
      document.querySelector("[data-tool-options-panel]")?.getAttribute("data-open") === "false");
    check("close button slides it back", true);
    // collapsed = invisible: the drawing area clips it (no painting past its
    // right edge while closed), and the expand tab is still there
    await page.waitForTimeout(300); // let the slide-out transition settle
    const leak = await page.evaluate(() => {
      const main = document.getElementById("main");
      const p = document.querySelector("[data-tool-options-panel]");
      const tab = document.querySelector("[data-tool-tab]");
      const mr = main.getBoundingClientRect(), pr = p.getBoundingClientRect();
      return {
        overflow: getComputedStyle(main).overflowX,
        outside: pr.left >= mr.right - 1,
        tabVisible: !!tab && !tab.hidden,
      };
    });
    check("collapsed panel is clipped out of view, tab remains",
      leak.overflow === "hidden" && leak.outside && leak.tabVisible, JSON.stringify(leak));

    // ---------- 8b. long-press tool settings popup (§6.36) ----------
    // a quick tap still selects and opens nothing
    await page.click('[data-tool="core.pencil"]');
    check("quick tap selects tool, no popup",
      (await page.locator("[data-tool-settings-popup]").count()) === 0
      && (await page.getAttribute('[data-tool="core.pencil"]', "aria-pressed")) === "true");
    // long-press: pointerdown, hold past the 450ms threshold, release
    const pressBtn = (id, type) => page.evaluate(([sel, t]) => {
      const b = document.querySelector(sel);
      const r = b.getBoundingClientRect();
      b.dispatchEvent(new PointerEvent(t, {
        pointerId: 21, pointerType: "touch", isPrimary: true,
        button: t === "pointerdown" ? 0 : -1, buttons: t === "pointerdown" ? 1 : 0,
        clientX: r.left + r.width / 2, clientY: r.top + r.height / 2,
        bubbles: true, cancelable: true,
      }));
    }, [`[data-tool="${id}"]`, type]);
    await pressBtn("core.eraser", "pointerdown");
    await page.waitForTimeout(600);
    await page.waitForSelector("[data-tool-settings-popup]", { timeout: 3000 });
    const popupText = await page.textContent("[data-tool-settings-popup]");
    check("long-press opens that tool's settings popup", (popupText ?? "").includes("Eraser"), (popupText ?? "").slice(0, 60));
    check("long-press does not switch the active tool",
      (await page.getAttribute('[data-tool="core.eraser"]', "aria-pressed")) === "false");
    await pressBtn("core.eraser", "pointerup");
    // clicking off the popup closes it
    await page.click(".modal-back", { position: { x: 10, y: 10 } });
    await page.waitForFunction(() => !document.querySelector("[data-tool-settings-popup]"));
    check("clicking off the popup closes it", true);

    // ---------- 8c. magic select + smudge (§6.37) ----------
    check("magic select + smudge are in the tool grid",
      (await page.locator('[data-tool="core.magic"]').count()) === 1
      && (await page.locator('[data-tool="core.smudge"]').count()) === 1);
    const P = (px, py) => [20 + 0.35 * px, 20 + 0.35 * py]; // page -> canvas at viewReset
    // mouse.* takes VIEWPORT coords — the canvas sits right of the sidebar,
    // so add the canvas rect offset (the dispatchEvent helpers already do)
    const canvasRect = await page.evaluate(() => {
      const r = document.getElementById("view").getBoundingClientRect();
      return [r.left, r.top];
    });
    const MV = (px, py) => [canvasRect[0] + P(px, py)[0], canvasRect[1] + P(px, py)[1]];
    await page.evaluate(() => window.__gpen.viewReset());
    await page.click('[data-tool="core.pen"]');
    stroke(line(P(600, 900), P(1000, 1300)));
    await page.waitForTimeout(100); // the rAF loop swaps the cursor on tool change
    const penCursor = await page.evaluate(
      () => getComputedStyle(document.getElementById("view")).cursor);
    check("the tool icon is the mouse cursor (pen)",
      penCursor.includes("data:image/svg"), penCursor.slice(0, 60));
    const inkCount = () => page.evaluate(() => {
      const c = document.getElementById("view");
      const img = c.getContext("2d").getImageData(0, 0, c.width, c.height).data;
      let n = 0;
      for (let i = 0; i < img.length; i += 4) {
        // alpha gate: transparent canvas margin is not paper and not ink
        if (img[i + 3] > 0 && Math.abs(img[i] - 244) + Math.abs(img[i + 1] - 241) + Math.abs(img[i + 2] - 234) > 40) n++;
      }
      return n;
    });
    const ink0 = await inkCount();
    // magic-click ON the drawn stroke → the ink (not the panel) is selected
    await page.click('[data-tool="core.magic"]');
    await page.mouse.click(...MV(800, 1100));
    check("magic click selects the drawn ink (content-aware)",
      await page.evaluate(() => !!window.__gpen.editor.selectionMask));
    // status-line feedback (§6.37c) + the wand's normal-pointer cursor (§6.38b)
    const msgText = await page.textContent("#msg");
    check("magic select reports feedback on the status line",
      /ink selected/.test(msgText ?? ""), `msg=${msgText}`);
    const wandCursor = await page.evaluate(
      () => getComputedStyle(document.getElementById("view")).cursor);
    check("the wand uses the normal pointer cursor",
      wandCursor === "default" || wandCursor === "auto", wandCursor);
    // the colour chooser recolors the selected ink (§6.38b)
    await page.evaluate(() => {
      const inp = document.getElementById("selection-color");
      const set = Object.getOwnPropertyDescriptor(
        window.HTMLInputElement.prototype, "value").set;
      set.call(inp, "#ff0000"); // native setter bypasses React's value tracker
      inp.dispatchEvent(new Event("input", { bubbles: true }));
      inp.dispatchEvent(new Event("change", { bubbles: true }));
    });
    await page.waitForTimeout(150);
    const redPix = await page.evaluate(() => {
      const p = window.__gpen.editor.surface.page.grid.getPixel(800, 1100);
      return p ? [p[0], p[1], p[2], p[3]] : null;
    });
    check("the colour chooser recolors the selected ink",
      !!redPix && redPix[0] > 200 && redPix[1] < 80 && redPix[2] < 80 && redPix[3] > 0,
      JSON.stringify(redPix));
    // copy it, move the cursor elsewhere, paste → ink duplicated
    await page.keyboard.press("Control+c");
    await page.mouse.move(...MV(1200, 1600));
    await page.keyboard.press("Control+v");
    await page.waitForTimeout(200);
    check("magic copy + paste duplicates the ink", (await inkCount()) > ink0 + 50,
      `before=${ink0} after=${await inkCount()}`);
    // selection effects toolbar (§6.38): appears with the selection; grow
    // expands the mask; flip-h moves the ink to the mirrored side
    check("selection bar appears with the selection",
      (await page.locator("[data-selection-bar]").count()) === 1);
    const maskCount = () => page.evaluate(() => {
      const m = window.__gpen.editor.selectionMask;
      if (!m) return -1;
      let n = 0; for (const v of m.data) n += v; return n;
    });
    const mc0 = await maskCount();
    await page.click('[data-selection-bar] button[title="Grow the selection"]');
    await page.waitForTimeout(100);
    check("grow expands the selection", (await maskCount()) > mc0,
      `${mc0} -> ${await maskCount()}`);
    const inkBox = (x0, y0, x1, y1) => page.evaluate(([a, b, c, d]) => {
      const cnv = document.getElementById("view");
      const dpr = window.devicePixelRatio || 1;
      const img = cnv.getContext("2d").getImageData(
        Math.round(a * dpr), Math.round(b * dpr),
        Math.round((c - a) * dpr), Math.round((d - b) * dpr)).data;
      let n = 0;
      for (let i = 0; i < img.length; i += 4) {
        if (img[i + 3] > 0 && Math.abs(img[i] - 244) + Math.abs(img[i + 1] - 241) + Math.abs(img[i + 2] - 234) > 40) n++;
      }
      return n;
    }, [P(x0, y0)[0], P(x0, y0)[1], P(x1, y1)[0], P(x1, y1)[1]]);
    const leftBox = [600, 900, 700, 1000]; // the stroke's start-side end
    const beforeBox = await inkBox(...leftBox);
    await page.click('[data-selection-bar] button[title="Flip horizontal"]');
    await page.waitForTimeout(150);
    const afterBox = await inkBox(...leftBox);
    check("flip moves the ink to the mirrored side",
      beforeBox > 20 && afterBox * 4 < beforeBox, `box ${beforeBox} -> ${afterBox}`);
    // Escape clears the magic selection (§6.37b)
    await page.keyboard.press("Escape");
    check("Escape clears the magic selection",
      await page.evaluate(() => !window.__gpen.editor.selectionMask));
    // finger tap with the wand selects too — the touch path used to skip it (§6.37b)
    await page.evaluate(([x, y]) => {
      const canvas = document.getElementById("view");
      const rect = canvas.getBoundingClientRect();
      const ev = (type) => new PointerEvent(type, {
        pointerId: 9, pointerType: "touch", isPrimary: true, button: 0,
        buttons: type === "pointerup" ? 0 : 1,
        clientX: rect.left + x, clientY: rect.top + y, bubbles: true, cancelable: true,
      });
      canvas.dispatchEvent(ev("pointerdown"));
      canvas.dispatchEvent(ev("pointerup"));
    }, P(800, 1100));
    check("finger tap with the wand selects",
      await page.evaluate(() => !!window.__gpen.editor.selectionMask));
    // Delete erases the selected ink (GIMP parity, §6.38) — assert on the
    // grid pixel: the canvas-wide count is polluted by the marching-ants
    // outline (blue + halo pixels differ from paper and count as "ink")
    const gridAlpha = () => page.evaluate(
      () => window.__gpen.editor.surface.page.grid.getPixel(800, 1100)?.[3] ?? -1);
    const beforeDel = await gridAlpha();
    await page.keyboard.press("Delete");
    await page.waitForTimeout(150);
    const afterDel = await gridAlpha();
    check("Delete erases the selected ink", beforeDel > 20 && afterDel === 0,
      `alpha ${beforeDel} -> ${afterDel}`);
    // re-seed ink for the smudge check (Delete cleared the stroke).
    // Anti-diagonal so the smudge drag (main diagonal) CROSSES it — smudging
    // along the same line as the ink just re-blends it and moves no centroid.
    await page.keyboard.press("Escape");
    await page.click('[data-tool="core.pen"]');
    stroke(line(P(600, 1300), P(1000, 900)));
    await page.waitForTimeout(200); // let the rAF loop repaint before sampling
    // smudge drag through the ink shifts its centroid along the drag
    const centroidX = () => page.evaluate(() => {
      const c = document.getElementById("view");
      const img = c.getContext("2d").getImageData(0, 0, c.width, c.height).data;
      let n = 0, sx = 0;
      for (let i = 0; i < img.length; i += 4) {
        if (img[i + 3] > 0 && Math.abs(img[i] - 244) + Math.abs(img[i + 1] - 241) + Math.abs(img[i + 2] - 234) > 40) {
          n++; sx += (i / 4) % c.width;
        }
      }
      return n ? sx / n : 0;
    });
    await page.click('[data-tool="core.smudge"]');
    const cx0 = await centroidX();
    stroke(line(P(700, 1000), P(1100, 1400)));
    await page.waitForTimeout(200); // let the rAF loop repaint before sampling
    const cx1 = await centroidX();
    check("smudge pushes ink along the stroke", cx1 > cx0 + 2, `cx ${cx0.toFixed(1)} -> ${cx1.toFixed(1)}`);

    // ---------- 8. tool options: size/color overrides (persisted, resettable) ----------
    await pickTool("core.pen");
    await page.click("[data-tool-options]");
    await page.waitForFunction(() =>
      document.querySelector("[data-tool-options-panel]")?.getAttribute("data-open") === "true");
    const setRange = (sel, v) => page.evaluate(([s, val]) => {
      const el = document.querySelector(s);
      const set = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, "value").set;
      set.call(el, String(val));
      el.dispatchEvent(new Event("input", { bubbles: true }));
    }, [sel, v]);
    await setRange("[data-tool-size]", 30);
    await page.fill("[data-tool-color]", "#cc2222");
    await page.click("[data-tool-options-close]");
    await page.waitForFunction(() =>
      document.querySelector("[data-tool-options-panel]")?.getAttribute("data-open") === "false");
    check("tool options panel edits size + color of the active tool", true);

    // the override persists to the library store and paints red, big ink
    const persisted = await page.evaluate(async () => {
      const raw = await window.__gpen.editor.store.read("tools/overrides.json");
      return raw ? JSON.parse(new TextDecoder().decode(raw)) : null;
    });
    check("tool override persisted to tools/overrides.json",
      !!persisted?.["core.pen"] && persisted["core.pen"].baseSize === 30 &&
      persisted["core.pen"].color?.r === 204 && persisted["core.pen"].color?.g === 34,
      JSON.stringify(persisted));
    await stroke(line(S(400, 1400), S(700, 1400)));
    await frame();
    const penRed = await redInk(130, 480, 280, 520);
    check("overridden pen paints in the custom color", penRed > 30, `got ${penRed}`);

    // reset restores defaults
    await page.click("[data-tool-options]");
    await page.waitForFunction(() =>
      document.querySelector("[data-tool-options-panel]")?.getAttribute("data-open") === "true");
    await page.click("[data-tool-reset]");
    await page.click("[data-tool-options-close]");
    await page.waitForFunction(() =>
      document.querySelector("[data-tool-options-panel]")?.getAttribute("data-open") === "false");
    const afterReset = await page.evaluate(async () => {
      const raw = await window.__gpen.editor.store.read("tools/overrides.json");
      const o = raw ? JSON.parse(new TextDecoder().decode(raw)) : {};
      return o["core.pen"] ?? null;
    });
    check("reset removes the tool override", afterReset === null, JSON.stringify(afterReset));
  } finally {
    await browser.close();
  }

  if (failures.length) throw new Error(`${failures.length} check(s) failed: ${failures.join("; ")}`);
  console.log("M3 E2E: all checks passed");
}
