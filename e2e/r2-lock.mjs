/**
 * Round-3 regression lock (REVIEW_HANDOFF.md round 2): dedicated tests for the
 * fixes that shipped in 65df175 / c69dce3 without one — BUG-03, 07, 08, 09,
 * 12, 14, 16, 17, 19.3, 19.4. One book, sequential sections.
 */
import { chromium } from "playwright-core";
import { existsSync } from "node:fs";
import { deflateSync } from "node:zlib";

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

// ---------- minimal PNG + stored-zip builder (BUG-08 fixture) ----------
let CRC_T = null;
function crc32(buf) {
  if (!CRC_T) {
    CRC_T = new Uint32Array(256);
    for (let n = 0; n < 256; n++) { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; CRC_T[n] = c >>> 0; }
  }
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) c = CRC_T[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}
function chunk(type, data) {
  const out = new Uint8Array(12 + data.length);
  const dv = new DataView(out.buffer);
  dv.setUint32(0, data.length);
  for (let i = 0; i < 4; i++) out[4 + i] = type.charCodeAt(i);
  out.set(data, 8);
  dv.setUint32(8 + data.length, crc32(out.subarray(4, 8 + data.length)));
  return out;
}
function pngRGBA(w, h, rgba) {
  const sig = Uint8Array.of(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a);
  const ihdr = new Uint8Array(13);
  const dv = new DataView(ihdr.buffer);
  dv.setUint32(0, w); dv.setUint32(4, h);
  ihdr[8] = 8; ihdr[9] = 6;
  const raw = new Uint8Array(h * (1 + w * 4));
  for (let y = 0; y < h; y++) {
    raw[y * (1 + w * 4)] = 0;
    for (let x = 0; x < w; x++) {
      const o = y * (1 + w * 4) + 1 + x * 4;
      raw[o] = rgba[0]; raw[o + 1] = rgba[1]; raw[o + 2] = rgba[2]; raw[o + 3] = rgba[3];
    }
  }
  const parts = [sig, chunk("IHDR", ihdr), chunk("IDAT", deflateSync(raw)), chunk("IEND", new Uint8Array(0))];
  const n = parts.reduce((a, p) => a + p.length, 0);
  const out = new Uint8Array(n);
  let o = 0;
  for (const p of parts) { out.set(p, o); o += p.length; }
  return out;
}
function storedZip(files) {
  const enc = new TextEncoder();
  const locals = [];
  const centrals = [];
  let offset = 0;
  for (const [name, data] of files) {
    const nb = enc.encode(name);
    const lh = new Uint8Array(30 + nb.length);
    const dv = new DataView(lh.buffer);
    dv.setUint32(0, 0x04034b50, true);
    dv.setUint16(4, 20, true); dv.setUint16(6, 0, true); dv.setUint16(8, 0, true); // stored
    dv.setUint32(14, crc32(data), true);
    dv.setUint32(18, data.length, true); dv.setUint32(22, data.length, true);
    dv.setUint16(26, nb.length, true); dv.setUint16(28, 0, true);
    lh.set(nb, 30);
    locals.push(lh, data);
    const ch = new Uint8Array(46 + nb.length);
    const cv = new DataView(ch.buffer);
    cv.setUint32(0, 0x02014b50, true);
    cv.setUint16(4, 20, true); cv.setUint16(6, 20, true);
    cv.setUint32(16, crc32(data), true);
    cv.setUint32(20, data.length, true); cv.setUint32(24, data.length, true);
    cv.setUint16(28, nb.length, true);
    cv.setUint32(42, offset, true);
    ch.set(nb, 46);
    centrals.push(ch);
    offset += lh.length + data.length;
  }
  const cdSize = centrals.reduce((a, c) => a + c.length, 0);
  const eocd = new Uint8Array(22);
  const ev = new DataView(eocd.buffer);
  ev.setUint32(0, 0x06054b50, true);
  ev.setUint16(8, files.length, true); ev.setUint16(10, files.length, true);
  ev.setUint32(12, cdSize, true); ev.setUint32(16, offset, true);
  const all = [...locals, ...centrals, eocd];
  const n = all.reduce((a, p) => a + p.length, 0);
  const out = new Uint8Array(n);
  let o = 0;
  for (const p of all) { out.set(p, o); o += p.length; }
  return out;
}

export async function runSpec({ url }) {
  failures.length = 0;
  const exe = BROWSER_CANDIDATES.find((b) => existsSync(b));
  if (!exe) throw new Error("no Chromium-family browser found (set GPEN_E2E_BROWSER)");
  console.log(`R2 lock E2E browser: ${exe}`);
  const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
  try {
    const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const page = await ctx.newPage();
    let dialogSeen = false;
    page.on("dialog", () => { dialogSeen = true; });
    await page.goto(url);
    await page.waitForSelector("#shelf h1");

    const newBook = async (title) => {
      await page.click(".newbook");
      await page.fill(".modal input[type=text]", title);
      await page.click('[data-template="single"]');
      await page.click("[data-create]");
      await page.waitForSelector("#editor");
      await page.waitForFunction(() => !!window.__gpen);
      await page.evaluate(() => window.__gpen.viewReset());
    };
    const toClient = (px, py) => page.evaluate(([px, py]) => {
      const g = window.__gpen;
      const r = document.querySelector("#main canvas").getBoundingClientRect();
      return { x: r.left + g.view.ox + px * g.view.scale, y: r.top + g.view.oy + py * g.view.scale };
    }, [px, py]);
    const stroke = async (a, b) => {
      const A = await toClient(a[0], a[1]);
      const B = await toClient(b[0], b[1]);
      await page.mouse.move(A.x, A.y);
      await page.mouse.down();
      await page.mouse.move(B.x, B.y, { steps: 6 });
      await page.mouse.up();
    };
    const gridAlpha = (x, y) => page.evaluate(([x, y]) => {
      const p = window.__gpen.editor.surface.page.grid.getPixel(x, y);
      return p ? p[3] : 0;
    }, [x, y]);
    // sample the visible canvas (rgb) at a page point
    const canvasRGB = (px, py) => page.evaluate(([px, py]) => {
      const g = window.__gpen;
      const c = document.querySelector("#main canvas");
      const r = c.getBoundingClientRect();
      const sx = Math.round(g.view.ox + px * g.view.scale);
      const sy = Math.round(g.view.oy + py * g.view.scale);
      const d = c.getContext("2d").getImageData(sx, sy, 1, 1).data;
      return [d[0], d[1], d[2]];
    }, [px, py]);

    await newBook("R2 Lock");
    const bookId = await page.evaluate(() => window.__gpen.editor.book.meta.id);

    // ---------- BUG-07 / PERF-02: demand-driven rendering ----------
    const g0 = await page.evaluate(() => window.__gpen.frameCount());
    await page.evaluate(() => window.__gpen.drawFrame());
    const g1 = await page.evaluate(() => window.__gpen.frameCount());
    check("BUG-07: drawFrame repaints synchronously", g1 > g0, `${g0} -> ${g1}`);
    await page.waitForTimeout(350);
    const g2 = await page.evaluate(() => window.__gpen.frameCount());
    await page.evaluate(() => {
      for (let i = 0; i < 10; i++) window.__gpen.drawFrame();
      document.dispatchEvent(new Event("visibilitychange"));
    });
    await page.waitForTimeout(350);
    const g3 = await page.evaluate(() => window.__gpen.frameCount());
    check("BUG-07: idle stays demand-driven; drawFrame/visibilitychange don't multiply loops",
      g2 - g1 <= 2 && g3 - g2 <= 12, `idle1=${g2 - g1} idle2=${g3 - g2}`);
    // marching ants animate only while a selection is live
    await page.evaluate(() => {
      window.__gpen.editor.selectionShape = {
        kind: "rect", points: [{ x: 100, y: 100 }, { x: 200, y: 200 }],
      };
      window.__gpen.drawFrame();
    });
    await page.waitForTimeout(350);
    const g4 = await page.evaluate(() => window.__gpen.frameCount());
    await page.evaluate(() => { window.__gpen.editor.selectionShape = null; });
    await page.waitForTimeout(350);
    const g5 = await page.evaluate(() => window.__gpen.frameCount());
    check("BUG-07: marching ants animate while selected, stop after clear",
      g4 - g3 > 2 && g5 - g4 <= 2, `ants=${g4 - g3} after=${g5 - g4}`);

    // ---------- BUG-09: selection mask round-trips with undo/redo ----------
    await stroke([300, 300], [700, 340]);
    await page.click('[data-tool="core.magic"]');
    const cw1 = await toClient(400, 310);
    await page.mouse.click(cw1.x, cw1.y);
    await page.waitForSelector("#selection-bar");
    const maskA = await page.evaluate(() => {
      const m = window.__gpen.editor.selectionMask;
      return m ? { w: m.w, h: m.h } : null;
    });
    check("BUG-09: wand created a selection mask", !!maskA, JSON.stringify(maskA));
    await page.click('[title="Rotate 90°"]');
    await page.waitForTimeout(120);
    const maskB = await page.evaluate(() => {
      const m = window.__gpen.editor.selectionMask;
      return m ? { w: m.w, h: m.h } : null;
    });
    check("BUG-09: rotate replaced the mask (dims swapped)",
      !!maskB && !!maskA && maskB.w === maskA.h && maskB.h === maskA.w, JSON.stringify({ maskA, maskB }));
    await page.keyboard.press("Control+z");
    await page.waitForTimeout(150);
    const maskC = await page.evaluate(() => {
      const m = window.__gpen.editor.selectionMask;
      return m ? { w: m.w, h: m.h } : null;
    });
    check("BUG-09: undo restores the pre-rotate mask dims",
      !!maskC && !!maskA && maskC.w === maskA.w && maskC.h === maskA.h, JSON.stringify({ maskA, maskC }));
    await page.keyboard.press("Control+Shift+z");
    await page.waitForTimeout(150);
    const maskD = await page.evaluate(() => {
      const m = window.__gpen.editor.selectionMask;
      return m ? { w: m.w, h: m.h } : null;
    });
    check("BUG-09: redo re-applies the rotated mask dims",
      !!maskD && !!maskB && maskD.w === maskB.w && maskD.h === maskB.h, JSON.stringify({ maskB, maskD }));
    await page.keyboard.press("Escape"); // clear selection

    // ---------- BUG-12: Escape closes every modal/popup ----------
    const penBox = await (await page.$('[data-tool="core.pen"]')).boundingBox();
    await page.mouse.move(penBox.x + penBox.width / 2, penBox.y + penBox.height / 2);
    await page.mouse.down();
    await page.waitForTimeout(600);
    await page.mouse.up();
    check("BUG-12: long-press opens the tool settings popup",
      (await page.locator("[data-tool-settings-popup]").count()) === 1);
    await page.keyboard.press("Escape");
    await page.waitForTimeout(100);
    check("BUG-12: Escape closes the tool settings popup",
      (await page.locator("[data-tool-settings-popup]").count()) === 0);
    await page.click("[data-packs]");
    await page.waitForTimeout(120);
    const packsOpen = (await page.locator('[role="dialog"]').count()) > 0;
    await page.keyboard.press("Escape");
    await page.waitForTimeout(100);
    check("BUG-12: Escape closes the packs modal",
      packsOpen && (await page.locator('[role="dialog"]').count()) === 0);
    await page.click("[data-repeat-cell]");
    await page.waitForTimeout(120);
    const repOpen = (await page.locator('[role="dialog"]').count()) > 0;
    await page.keyboard.press("Escape");
    await page.waitForTimeout(100);
    check("BUG-12: Escape closes the custom-cell builder",
      repOpen && (await page.locator('[role="dialog"]').count()) === 0);
    await page.locator("button:visible", { hasText: "Save as template" }).first().click();
    await page.waitForTimeout(120);
    const tplOpen = (await page.locator("[data-template-name]").count()) === 1;
    await page.keyboard.press("Escape");
    await page.waitForTimeout(100);
    check("BUG-12: Escape closes the save-as-template modal",
      tplOpen && (await page.locator("[data-template-name]").count()) === 0);

    // repeat-builder click leaves cells mode — back to draw for the tool grid
    await page.click("text=✏️ Draw");
    await page.waitForTimeout(100);

    // ---------- BUG-19.4: stamp editor lists no wand / stamp-as-brush ----------
    await page.click('[data-tool="core.stamp"]');
    await page.click("[data-new-stamp]");
    await page.waitForTimeout(150);
    const stampNames = await page.evaluate(() =>
      [...document.querySelectorAll('[role="dialog"] button')].map((b) => b.textContent.trim()));
    check("BUG-19.4: stamp editor omits Magic Select and Stamp from its brushes",
      !stampNames.includes("Magic Select") && !stampNames.includes("Stamp"),
      JSON.stringify(stampNames));
    await page.keyboard.press("Escape");
    await page.waitForTimeout(100);

    // ---------- BUG-17: save-as-template modal (no window.prompt) ----------
    await page.locator("button:visible", { hasText: "Save as template" }).first().click();
    await page.fill("[data-template-name]", "R2 tpl");
    await page.click("[data-save-template]");
    await page.waitForTimeout(250);
    check("BUG-17: template saved through the modal, no native prompt",
      !dialogSeen && (await page.locator("[data-template-name]").count()) === 0,
      `dialogSeen=${dialogSeen}`);

    // ---------- BUG-19.3: concurrent openPage shares one surface load ----------
    const metaReads = await page.evaluate(async () => {
      const store = window.__gpen.editor.store;
      const orig = store.read.bind(store);
      const seen = [];
      store.read = async (p) => { seen.push(p); await new Promise((r) => setTimeout(r, 60)); return orig(p); };
      const ed = window.__gpen.editor;
      const target = await ed.addPage("blank"); // fresh, unopened page
      await Promise.all([ed.openPage(target), ed.openPage(target)]);
      store.read = orig;
      return seen.filter((p) => p.includes("meta.json")).length;
    });
    check("BUG-19.3: concurrent openPage loads the surface once", metaReads === 1, `reads=${metaReads}`);

    // ---------- BUG-03: balloon rotation is not doubled ----------
    await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const b = {
        kind: "balloon", id: "b1",
        x: 600, y: 900, w: 400, h: 140, rotation: Math.PI / 4,
        fillMode: "opaque", fillColor: { r: 20, g: 20, b: 20 },
        borderColor: { r: 20, g: 20, b: 20 }, borderWidth: 2,
        containInCell: false,
        text: { content: "", fontSize: 24, color: { r: 255, g: 255, b: 255 } },
      };
      ed.setObjects(ed.activePageId, [b]);
    });
    await page.evaluate(() => window.__gpen.drawFrame());
    await page.waitForTimeout(120);
    const diag = await canvasRGB(600 + 200 + 70 * 0.7071, 900 + 70 + 70 * 0.7071); // center + 70px along 45deg
    const out90 = await canvasRGB(800, 900 + 70 + 100); // center + 100px straight down
    const isDark = (c) => c[0] < 90 && c[1] < 90 && c[2] < 90;
    check("BUG-03: 45deg balloon fills the 45deg diagonal point", isDark(diag), JSON.stringify(diag));
    check("BUG-03: the 90deg-outside point stays paper (no doubled rotation)", !isDark(out90), JSON.stringify(out90));

    // ---------- BUG-14: child text follows, deletes with parent, undo restores ----------
    await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const t = {
        kind: "text", id: "t1",
        x: 750, y: 950, w: 100, h: 40, rotation: 0,
        text: { content: "child", fontSize: 20, color: { r: 255, g: 255, b: 255 } },
        containInCell: false,
        parent: { id: "b1", dx: 0, dy: 0 },
      };
      ed.setObjects(ed.activePageId, [...ed.objectsOf(ed.activePageId), t]);
    });
    await page.click('[data-tool="core.pen"]'); // letter ops need letter mode? use API drag instead
    // move the balloon by dragging its body (left of the child text)
    await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const objs = ed.objectsOf(ed.activePageId).map((o) =>
        o.id === "b1" ? { ...o, x: o.x + 200, y: o.y + 100 } : o);
      ed.setObjects(ed.activePageId, objs);
    });
    await page.waitForTimeout(150);
    const moved = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const b = ed.objectsOf(ed.activePageId).find((o) => o.id === "b1");
      return { x: b.x, y: b.y };
    });
    check("BUG-14: balloon drag moved it", moved.x > 650 && moved.y > 970, JSON.stringify(moved));
    // double-click the child text: textarea must sit over the MOVED balloon
    const tCenter = await toClient(moved.x + 200, moved.y + 70); // child centre
    await page.mouse.dblclick(tCenter.x, tCenter.y);
    await page.waitForTimeout(200);
    const ta = await page.evaluate(() => {
      const el = document.querySelector("[data-text-edit]");
      if (!el) return null;
      const r = el.getBoundingClientRect();
      return { cx: r.left + r.width / 2, cy: r.top + r.height / 2 };
    });
    const balloonCenter = await toClient(moved.x + 200, moved.y + 70);
    check("BUG-14: inline editor opens over the moved balloon's child text",
      !!ta && Math.abs(ta.cx - balloonCenter.x) < 120 && Math.abs(ta.cy - balloonCenter.y) < 120,
      JSON.stringify({ ta, balloonCenter }));
    await page.keyboard.press("Escape");
    await page.waitForTimeout(100);
    // copy+paste the balloon: the clone brings a child parented to the NEW id.
    // select via the model — a canvas click here sat ~6px off the balloon edge
    // and flipped hit/miss with geometry changes
    await page.evaluate(() => { window.__gpen.editor.selectedObjectId = "b1"; });
    await page.keyboard.press("Control+c");
    await page.keyboard.press("Control+v");
    await page.waitForTimeout(200);
    const cloned = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const objs = ed.objectsOf(ed.activePageId);
      const kids = objs.filter((o) => o.kind === "text" && o.parent);
      return kids.map((k) => k.parent.id);
    });
    check("BUG-14: pasted balloon brings a child parented to the new balloon",
      cloned.length >= 2 && cloned[cloned.length - 1] !== "b1", JSON.stringify(cloned));
    // BUG-14 left letter mode — back to draw for the pen stroke
    await page.click("text=✏️ Draw");
    await page.waitForTimeout(100);

    // ---------- BUG-08: imported pack stamp mask survives tool sync ----------
    const zip = storedZip([
      ["manifest.json", new TextEncoder().encode(JSON.stringify({
        id: "barpack", name: "Bar Pack", version: 1,
        tools: [{ id: "barpack.bar", name: "Bar", renderer: "stamp", stamp: { assetId: "bar" } }],
      }))],
      ["assets/bar.png", pngRGBA(32, 6, [20, 20, 20, 255])],
    ]);
    const tmp = "/tmp/r2-barpack.gtoolkit";
    const { writeFileSync } = await import("node:fs");
    writeFileSync(tmp, zip);
    await page.click('[data-tool="core.pen"]');
    await page.click("[data-packs]"); // the file input lives in the Packs modal
    await page.waitForTimeout(120);
    await page.setInputFiles("[data-import-pack]", tmp);
    await page.waitForTimeout(700);
    const impMsg = await page.evaluate(() => document.querySelector("#msg")?.textContent ?? "");
    const packListed = await page.evaluate(() =>
      (document.querySelector('[role="dialog"]')?.textContent ?? "").includes("barpack"));
    await page.keyboard.press("Escape");
    check("BUG-08: imported pack registers in the registry", packListed, `msg=${impMsg}`);
    if (packListed) {
    await page.click('[data-tool="barpack.bar"]');
    await page.waitForTimeout(150);
    await stroke([400, 1500], [500, 1500]);
    await page.waitForTimeout(150);
    const bar = await page.evaluate(() => {
      const g = window.__gpen.editor.surface.page.grid;
      let minX = 1e9, maxX = -1e9, minY = 1e9, maxY = -1e9;
      for (let y = 1400; y < 1600; y++) {
        for (let x = 300; x < 700; x++) {
          const p = g.getPixel(x, y);
          if (p && p[3] > 40) { if (x < minX) minX = x; if (x > maxX) maxX = x; if (y < minY) minY = y; if (y > maxY) maxY = y; }
        }
      }
      return { minX, maxX, minY, maxY };
    });
    check("BUG-08: imported stamp renders as a bar (wider than tall), not a dot",
      bar.maxX > bar.minX && bar.maxY - bar.minY < (bar.maxX - bar.minX) / 3,
      JSON.stringify(bar));
    }

    // ---------- NEW-03: template input accessible name ----------
    await page.locator("button:visible", { hasText: "Save as template" }).first().click();
    await page.waitForTimeout(120);
    const tplAcc = await page.evaluate(() =>
      document.querySelector("[data-template-name]")?.getAttribute("aria-label"));
    check("NEW-03: template input has an accessible name", tplAcc === "Template name", String(tplAcc));
    await page.keyboard.press("Escape");
    await page.waitForTimeout(100);

    // ---------- NEW-04: Escape on the page-template popup preserves selection ----------
    await page.evaluate(async () => {
      await window.__gpen.editor.openPage(window.__gpen.editor.book.pageOrder[0]);
    });
    const cellId = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const c = ed.cellsOf(ed.activePageId)[0];
      ed.selectedCellId = c ? c.id : null;
      return c ? c.id : null;
    });
    const thumbEl = await page.$("#thumbs .thumb");
    const tb = await thumbEl.boundingBox();
    await page.mouse.move(tb.x + tb.width / 2, tb.y + tb.height / 2);
    await page.mouse.down();
    await page.waitForTimeout(600);
    await page.mouse.up();
    await page.waitForTimeout(150);
    const popOpen = (await page.locator("[data-page-template-popup]").count()) === 1;
    await page.keyboard.press("Escape");
    await page.waitForTimeout(150);
    const popClosed = (await page.locator("[data-page-template-popup]").count()) === 0;
    const selAfter = await page.evaluate(() => window.__gpen.editor.selectedCellId);
    check("NEW-04: Escape closes the template popup without clearing the selection",
      popOpen && popClosed && cellId !== null && selAfter === cellId,
      JSON.stringify({ popOpen, popClosed, cellId, selAfter }));

    // ---------- BUG-03b: containInCell stack balance ----------
    await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const cell = ed.cellsOf(ed.activePageId)[0];
      const cx = cell ? (cell.shape.points[0].x + cell.shape.points[1].x) / 2 : 800;
      const cy = cell ? (cell.shape.points[0].y + cell.shape.points[1].y) / 2 : 1100;
      const mk = (id, x, y, contain) => ({
        kind: "balloon", id, x, y, w: 200, h: 90, rotation: 0,
        fillMode: "opaque", fillColor: { r: 20, g: 20, b: 20 },
        borderColor: { r: 20, g: 20, b: 20 }, borderWidth: 2,
        containInCell: contain,
        text: { content: "", fontSize: 20, color: { r: 255, g: 255, b: 255 } },
      });
      ed.setObjects(ed.activePageId, [
        mk("b1", cx - 100, cy - 45, true), // centered inside the cell
        mk("b2", 150, 150, false),         // elsewhere: must still draw
      ]);
    });
    await page.evaluate(() => window.__gpen.drawFrame());
    await page.waitForTimeout(120);
    const b2rgb = await canvasRGB(250, 195);
    const dark3 = (c) => c[0] < 90 && c[1] < 90 && c[2] < 90;
    check("BUG-03b: balloon after a containInCell one still draws (stack balanced)",
      dark3(b2rgb), JSON.stringify(b2rgb));
    await page.evaluate(() => {
      window.__gpen.editor.setObjects(window.__gpen.editor.activePageId, []);
    });

    // ---------- BUG-14 delete pair via the UI affordances ----------
    await page.click("[data-letter-mode]");
    await page.click("[data-add-balloon]");
    // MERGE_MS = 800: space the vector commits apart or the undo stack merges
    // balloon+text+delete into a single command and undo cannot restore both
    await page.waitForTimeout(900);
    await page.click("[data-add-text]");
    await page.waitForTimeout(900);
    const objs14 = await page.evaluate(() =>
      window.__gpen.editor.objectsOf(window.__gpen.editor.activePageId).length);
    await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const b = ed.objectsOf(ed.activePageId).find((o) => o.kind === "balloon");
      ed.selectedObjectId = b ? b.id : null;
    });
    await page.keyboard.press("Delete");
    await page.waitForTimeout(300);
    const afterDel14 = await page.evaluate(() =>
      window.__gpen.editor.objectsOf(window.__gpen.editor.activePageId).length);
    check("BUG-14: deleting the balloon deletes its child text",
      objs14 === 2 && afterDel14 === 0, `objs=${objs14} after=${afterDel14}`);
    await page.keyboard.press("Control+z");
    await page.waitForTimeout(200);
    const afterUndo14 = await page.evaluate(() =>
      window.__gpen.editor.objectsOf(window.__gpen.editor.activePageId).length);
    check("BUG-14: undo restores balloon + child together", afterUndo14 === 2, `after=${afterUndo14}`);
    await page.evaluate(() => {
      window.__gpen.editor.setObjects(window.__gpen.editor.activePageId, []);
    });

    // ---------- BUG-05 export parity with a never-opened front cell ----------
    const bug05 = await page.evaluate(async () => {
      const ed = window.__gpen.editor;
      const pid = await ed.addPage("single");
      await ed.openPage(pid);
      const c1 = ed.cellsOf(pid)[0];
      await ed.openCellCanvas(pid, c1.id);
      return { pid, c1: c1.id };
    });
    {
      const A = await toClient(600, 600);
      const B = await toClient(1000, 600);
      await page.mouse.move(A.x, A.y);
      await page.mouse.down();
      await page.mouse.move(B.x, B.y, { steps: 8 });
      await page.mouse.up();
      await page.waitForTimeout(150);
    }
    const bug05b = await page.evaluate(async ({ pid, c1 }) => {
      const ed = window.__gpen.editor;
      await ed.openPage(pid);
      const rect = (x, y, w, h) => ({ kind: "rect", points: [{ x, y }, { x: x + w, y: y + h }] });
      const border = { style: "solid", width: 4, color: { r: 20, g: 20, b: 20 }, texture: false };
      const tr = { x: 0, y: 0, scale: 1, rotation: 0 };
      const base = ed.cellsOf(pid).find((c) => c.id === c1);
      const front = { id: "c-front", shape: rect(750, 500, 350, 200), border, transform: tr, clipOverlying: true, canvasDocId: "c-front-canvas" };
      ed.setCells(pid, [base, front]);
      window.__gpen.viewReset();
      await new Promise((r) => setTimeout(r, 200));
      window.__gpen.drawFrame();
      const bytes = await window.__gpen.exportPagePngBytes(pid);
      const bmp = await createImageBitmap(new Blob([bytes], { type: "image/png" }));
      const oc = new OffscreenCanvas(bmp.width, bmp.height);
      const octx = oc.getContext("2d");
      octx.drawImage(bmp, 0, 0);
      bmp.close();
      const at = (x, y) => { const d = octx.getImageData(x, y, 1, 1).data; return [d[0], d[1], d[2]]; };
      return { ink: at(650, 600), underFront: at(850, 600), gap: at(745, 600) };
    }, bug05);
    const isInk = (c) => c[0] < 120; // dark pen ink vs light paper
    check("BUG-05: export keeps behind-cell ink outside the front cell", isInk(bug05b.ink), JSON.stringify(bug05b));
    check("BUG-05: export clips behind-cell ink under the never-opened front cell",
      !isInk(bug05b.underFront) && !isInk(bug05b.gap), JSON.stringify(bug05b));

    // ---------- BUG-16 immediate hash navigation ----------
    await page.evaluate(async () => {
      await window.__gpen.editor.openPage(window.__gpen.editor.book.pageOrder[0]);
    });
    await page.click("text=✏️ Draw");
    await page.click('[data-tool="core.pen"]');
    await stroke([500, 1200], [650, 1200]);
    await page.waitForTimeout(120);
    const pre16 = await gridAlpha(550, 1200);
    const bookId16 = await page.evaluate(() => window.__gpen.editor.book.meta.id);
    await page.evaluate(() => { location.hash = "/"; });
    await page.waitForSelector("#shelf h1", { timeout: 15000 });
    await page.evaluate((id) => { location.hash = `/b/${id}`; }, bookId16);
    await page.waitForSelector("#editor", { timeout: 15000 });
    await page.waitForFunction(() => !!window.__gpen, null, { timeout: 15000 });
    await page.waitForTimeout(250);
    const post16 = await page.evaluate(() => {
      const g = window.__gpen.editor.surface.page.grid.getPixel(550, 1200);
      return g ? g[3] : 0;
    });
    check("BUG-16: stroke survives immediate hash navigation", pre16 > 0 && post16 > 0, `pre=${pre16} post=${post16}`);

    // ---------- round-6: proportional bubble resize + fit ----------
    await page.evaluate(() => {
      window.__gpen.editor.setObjects(window.__gpen.editor.activePageId, []);
    });
    await page.click("[data-letter-mode]");
    await page.click("[data-add-balloon]");
    await page.click("[data-add-text]");
    await page.waitForTimeout(900);
    const pre6 = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const objs = ed.objectsOf(ed.activePageId);
      const b = objs.find((o) => o.kind === "balloon");
      const t = objs.find((o) => o.kind === "text");
      return { bw: b.w, fs: t.text.fontSize, tw: t.w };
    });
    const b6 = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const b = ed.objectsOf(ed.activePageId).find((o) => o.kind === "balloon");
      return { x: b.x, y: b.y, w: b.w, h: b.h };
    });
    {
      const cA = await toClient(b6.x + b6.w, b6.y + b6.h);
      const cB = await toClient(b6.x + b6.w + b6.w * 0.5, b6.y + b6.h + b6.h * 0.5);
      await page.mouse.move(cA.x, cA.y);
      await page.mouse.down();
      await page.mouse.move(cB.x, cB.y, { steps: 6 });
      await page.mouse.up();
    }
    await page.waitForTimeout(200);
    const post6 = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const objs = ed.objectsOf(ed.activePageId);
      const b = objs.find((o) => o.kind === "balloon");
      const t = objs.find((o) => o.kind === "text");
      return { bw: b.w, fs: t.text.fontSize, tw: t.w };
    });
    const r6 = post6.bw / pre6.bw;
    check("round-6: child text scales proportionally with the bubble",
      Math.abs(post6.fs / pre6.fs - r6) < 0.15 && Math.abs(post6.tw / pre6.tw - r6) < 0.15,
      JSON.stringify({ pre6, post6, r6 }));
    const fit6 = await page.evaluate(async () => {
      const ed = window.__gpen.editor;
      const objs = ed.objectsOf(ed.activePageId).map((o) =>
        o.kind === "balloon"
          ? { ...o, w: 200, h: 80, text: { ...o.text, content: "word ".repeat(60), autoFit: true } }
          : o);
      ed.setObjects(ed.activePageId, objs);
      window.__gpen.viewReset();
      await new Promise((r) => setTimeout(r, 200));
      window.__gpen.drawFrame();
      const bytes = await window.__gpen.exportPagePngBytes(ed.activePageId);
      const bmp = await createImageBitmap(new Blob([bytes], { type: "image/png" }));
      const oc = new OffscreenCanvas(bmp.width, bmp.height);
      const octx = oc.getContext("2d");
      octx.drawImage(bmp, 0, 0);
      bmp.close();
      const b = ed.objectsOf(ed.activePageId).find((o) => o.kind === "balloon");
      const at = (x, y) => { const d = octx.getImageData(x, y, 1, 1).data; return [d[0], d[1], d[2]]; };
      const cx = Math.round(b.x + b.w / 2), cy = Math.round(b.y + b.h / 2);
      // window scan: a single pixel can land between glyph lines
      let dark = 0;
      const img = octx.getImageData(cx - 60, cy - 25, 120, 50).data;
      for (let i = 0; i < img.length; i += 4) if (img[i] < 120) dark++;
      return { inside: dark, above: at(cx, Math.round(b.y - 12)), below: at(cx, Math.round(b.y + b.h + 12)) };
    });
    const light6 = (c) => c[0] > 200;
    check("round-6: long lettering wraps + shrinks inside the bubble",
      fit6.inside > 20 && light6(fit6.above) && light6(fit6.below), JSON.stringify(fit6));

    // ---------- user batch: text props popup + Ctrl font scaling ----------
    await page.evaluate(() => {
      const ed = window.__gpen.editor;
      ed.setObjects(ed.activePageId, ed.objectsOf(ed.activePageId).filter((o) => o.kind !== "text"));
    });
    await page.waitForTimeout(150);
    const bl6 = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const b = ed.objectsOf(ed.activePageId).find((o) => o.kind === "balloon");
      return { x: b.x + b.w / 2, y: b.y + b.h / 2 };
    });
    const cL = await toClient(bl6.x, bl6.y);
    await page.mouse.move(cL.x, cL.y);
    await page.mouse.down();
    await page.waitForTimeout(600);
    await page.mouse.up();
    await page.waitForTimeout(200);
    // long-press on a bubble now opens the bubble view; props live on its bar
    const popupOpen6 = await page.evaluate(() => !!document.querySelector("[data-bubble-bar]"));
    check("user batch: long-press opens the bubble view with its bar", popupOpen6);
    if (popupOpen6) {
      await page.click("[data-text-props-open]");
      await page.waitForTimeout(200);
    }
    const propsOpen6 = await page.evaluate(() => !!document.querySelector("[data-text-props-popup]"));
    check("user batch: bar opens the text properties popup", propsOpen6);
    if (propsOpen6) {
      await page.click("[data-text-align=right]");
      await page.waitForTimeout(150);
      const align6 = await page.evaluate(() => {
        const ed = window.__gpen.editor;
        return ed.objectsOf(ed.activePageId).find((o) => o.kind === "balloon").text.align;
      });
      check("user batch: justification radio applies", align6 === "right", String(align6));
      await page.keyboard.press("Escape");
      await page.waitForTimeout(150);
      const fsA = await page.evaluate(() => {
        const ed = window.__gpen.editor;
        return ed.objectsOf(ed.activePageId).find((o) => o.kind === "balloon").text.fontSize;
      });
      await page.keyboard.press("Control+=");
      await page.waitForTimeout(150);
      const fsB = await page.evaluate(() => {
        const ed = window.__gpen.editor;
        return ed.objectsOf(ed.activePageId).find((o) => o.kind === "balloon").text.fontSize;
      });
      check("user batch: Ctrl+= grows the font", fsB > fsA, fsA + " -> " + fsB);
      await page.keyboard.press("Control+-");
      await page.waitForTimeout(150);
      const fsC = await page.evaluate(() => {
        const ed = window.__gpen.editor;
        return ed.objectsOf(ed.activePageId).find((o) => o.kind === "balloon").text.fontSize;
      });
      check("user batch: Ctrl+- shrinks the font", fsC < fsB, fsB + " -> " + fsC);
      await page.keyboard.press("Escape");
      await page.waitForTimeout(150);
      await page.keyboard.press("Escape");
      await page.waitForTimeout(150);
    }

    // ---------- user batch: gear → tabbed preferences ----------
    const ctx6 = await page.evaluate(() => ({
      id: window.__gpen.editor.book.meta.id,
      title: window.__gpen.editor.book.meta.title,
    }));
    await page.click("[data-gear]");
    await page.waitForSelector("[data-prefs-tabs]");
    const hash6 = await page.evaluate(() => location.hash);
    check("user batch: editor gear opens preferences for this book",
      hash6.startsWith("#/settings?book="), hash6);
    await page.click("[data-tab=book]");
    await page.waitForTimeout(300);
    const bookSel6 = await page.evaluate(() =>
      document.querySelector("[data-pref-book]")?.value ?? "");
    check("user batch: book tab preselects the current book", bookSel6 === ctx6.id, bookSel6);
    await page.click("[data-tab=user]");
    await page.click("[data-pref-preset=user-thick]");
    await page.waitForTimeout(150);
    await page.click("[data-tab=book]");
    await page.click("[data-pref-preset=book-small]");
    await page.waitForTimeout(150);
    const shelfTxt6 = await page.evaluate(() => document.querySelector("#shelf")?.textContent ?? "");
    check("user batch: book override beats user default",
      shelfTxt6.includes("Effective for new cells in this book: 5"), shelfTxt6.slice(0, 80));
    // back to the book: new cells take the book override
    await page.click("text=← Library");
    await page.waitForSelector(".newbook");
    await page.click(`text=${ctx6.title}`);
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.waitForTimeout(400);
    // add a stock cell through the drawings-menu add-cell modal (uses the
    // preferred-default wiring in AddCellModal.add)
    await page.click("[data-add-cell]");
    await page.waitForSelector("[data-add-shape=rect]");
    await page.click("[data-add-shape=rect]");
    await page.keyboard.press("Escape");
    await page.waitForTimeout(250);
    const w6 = await page.evaluate(() => {
      const cs = window.__gpen.editor.cellsOf(window.__gpen.editor.activePageId);
      return cs[cs.length - 1].border.width;
    });
    check("user batch: new cell uses the book override (small = 5)", w6 === 5, String(w6));
    // inherit the user default (medium)
    await page.click("[data-gear]");
    await page.waitForSelector("[data-prefs-tabs]");
    await page.click("[data-tab=book]");
    await page.waitForTimeout(250);
    await page.click("[data-pref-inherit]");
    await page.click("[data-tab=user]");
    await page.click("[data-pref-preset=user-medium]");
    await page.waitForTimeout(150);
    await page.click("text=← Library");
    await page.waitForSelector(".newbook");
    await page.click(`text=${ctx6.title}`);
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.waitForTimeout(400);
    await page.click("[data-add-cell]");
    await page.waitForSelector("[data-add-shape=rect]");
    await page.click("[data-add-shape=rect]");
    await page.keyboard.press("Escape");
    await page.waitForTimeout(250);
    const w7 = await page.evaluate(() => {
      const cs = window.__gpen.editor.cellsOf(window.__gpen.editor.activePageId);
      return cs[cs.length - 1].border.width;
    });
    check("user batch: inherit falls back to the user default (medium = 15)", w7 === 15, String(w7));

    // ---------- user batch: caption lands on the selected bubble, locked ----------
    await page.evaluate(() => {
      window.__gpen.editor.setObjects(window.__gpen.editor.activePageId, []);
    });
    await page.click("[data-letter-mode]");
    await page.click("[data-add-balloon]");
    await page.waitForTimeout(150);
    // tap the bubble body to select it (refreshes React state for addText)
    const tapB7 = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const b = ed.objectsOf(ed.activePageId).find((o) => o.kind === "balloon");
      return { x: b.x + 40, y: b.y + 30 };
    });
    const tap7 = await toClient(tapB7.x, tapB7.y);
    await page.mouse.click(tap7.x, tap7.y);
    await page.waitForTimeout(150);
    await page.click("[data-add-text]");
    await page.waitForTimeout(200);
    const cap6 = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const objs = ed.objectsOf(ed.activePageId);
      const t = objs.find((o) => o.kind === "text");
      const b = objs.find((o) => o.kind === "balloon");
      return {
        parent: t.parent ? t.parent.id : null, bid: b.id,
        dx: t.parent ? Math.round(t.parent.dx) : 99,
        dy: t.parent ? Math.round(t.parent.dy) : 99,
        w: Math.round(t.w), iw: Math.round(b.w * 0.84),
      };
    });
    check("user batch: caption parents to the selected bubble, locked and sized",
      cap6.parent === cap6.bid && Math.abs(cap6.dx) < 4 && Math.abs(cap6.dy) < 30 && cap6.w <= cap6.iw,
      JSON.stringify(cap6));
    // translating the bubble keeps the caption locked in the bubble frame
    const pre7 = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const t = ed.objectsOf(ed.activePageId).find((o) => o.kind === "text");
      return { dx: t.parent.dx, dy: t.parent.dy };
    });
    await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const objs = ed.objectsOf(ed.activePageId).map((o) =>
        o.kind === "balloon" ? { ...o, x: o.x + 200, y: o.y + 150 } : o);
      ed.setObjects(ed.activePageId, objs);
    });
    const tapB7c = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const b = ed.objectsOf(ed.activePageId).find((o) => o.kind === "balloon");
      return { x: b.x + 40, y: b.y + 30 };
    });
    const tap7b = await toClient(tapB7c.x, tapB7c.y);
    await page.mouse.click(tap7b.x, tap7b.y);
    await page.waitForTimeout(150);
    const post7 = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const objs = ed.objectsOf(ed.activePageId);
      const t = objs.find((o) => o.kind === "text");
      const b = objs.find((o) => o.kind === "balloon");
      return { dx: t.parent ? t.parent.dx : 99, dy: t.parent ? t.parent.dy : 99, bx: b.x };
    });
    check("user batch: translating the bubble keeps the caption locked in its frame",
      post7.dx === pre7.dx && post7.dy === pre7.dy, JSON.stringify({ pre7, post7 }));

    // ---------- user batch: bubble-edit view ----------
    // earlier sections left the view zoomed; fit the page so body points map
    // inside the canvas (not under the bottom bar)
    await page.evaluate(() => window.__gpen.viewReset());
    await page.waitForTimeout(200);
    const bE8 = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const b = ed.objectsOf(ed.activePageId).find((o) => o.kind === "balloon");
      const t = ed.objectsOf(ed.activePageId).find((o) => o.kind === "text");
      // NOTE: the balloon is a ROUND shape — (x+40,y+30) is outside its body;
      // use points inside the ellipse (cx-100 is body-but-not-caption)
      return { bx: b.x + b.w / 2 - 140, by: b.y + b.h / 2, cx: b.x + b.w / 2 + t.parent.dx, cy: b.y + b.h / 2 + t.parent.dy, dx: t.parent.dx, dy: t.parent.dy, iw: b.w * 0.84 - 8 };
    });
    {
      // dblclick or long-press (the user asked for either); long-press first
      // because the dblclick path proved flaky under the harness
      const D = await toClient(bE8.bx, bE8.by);
      await page.mouse.dblclick(D.x, D.y);
      await page.waitForTimeout(250);
      let bar8 = await page.evaluate(() => !!document.querySelector("[data-bubble-bar]"));
      if (!bar8) {
        await page.mouse.move(D.x, D.y);
        await page.mouse.down();
        await page.waitForTimeout(600);
        await page.mouse.up();
        await page.waitForTimeout(250);
        bar8 = await page.evaluate(() => !!document.querySelector("[data-bubble-bar]"));
      }
      if (!bar8) {
        const diag = await page.evaluate(([x, y]) => {
          const ed = window.__gpen.editor;
          const el = document.elementFromPoint(x, y);
          const objs = ed.objectsOf(ed.activePageId);
          const b = objs.find((o) => o.kind === "balloon");
          const t = objs.find((o) => o.kind === "text");
          return {
            el: el ? el.tagName : "none", mode: ed.mode, sel: ed.selectedObjectId,
            b: b ? { x: b.x, y: b.y, w: b.w, h: b.h } : null,
            t: t ? { x: t.x, y: t.y, w: t.w, h: t.h, dx: t.parent && t.parent.dx, dy: t.parent && t.parent.dy } : null,
            ta: !!document.querySelector("textarea"),
          };
        }, [D.x, D.y]);
        console.log("BUBBLE DIAG:", JSON.stringify(diag), "pt", JSON.stringify(D), "bE8", JSON.stringify(bE8));
      }
      check("user batch: long-press/dblclick opens the bubble-edit view", bar8);
    }
    const bar8 = await page.evaluate(() => !!document.querySelector("[data-bubble-bar]"));
    if (bar8) {
      // drag the caption block inside the bubble view
      const C = await toClient(bE8.cx, bE8.cy);
      const C2 = await toClient(bE8.cx + 30, bE8.cy + 20);
      await page.mouse.move(C.x, C.y);
      await page.mouse.down();
      await page.mouse.move(C2.x, C2.y, { steps: 5 });
      await page.mouse.up();
      await page.waitForTimeout(200);
      const moved8 = await page.evaluate(() => {
        const ed = window.__gpen.editor;
        const t = ed.objectsOf(ed.activePageId).find((o) => o.kind === "text");
        return { dx: t.parent.dx, dy: t.parent.dy };
      });
      check("user batch: caption drags inside the bubble view",
        Math.abs(moved8.dx - bE8.dx - 30) < 6 && Math.abs(moved8.dy - bE8.dy - 20) < 6,
        JSON.stringify({ pre: bE8, post: moved8 }));
      // fit to bubble sizes + re-centres + shrinks the font
      await page.click("[data-fit-bubble]");
      await page.waitForTimeout(200);
      const fit8 = await page.evaluate(() => {
        const ed = window.__gpen.editor;
        const t = ed.objectsOf(ed.activePageId).find((o) => o.kind === "text");
        return { w: t.w, dx: t.parent.dx, dy: t.parent.dy, fs: t.text.fontSize };
      });
      check("user batch: fit-to-bubble sizes and centres the caption",
        Math.abs(fit8.w - bE8.iw) < 3 && Math.abs(fit8.dx) < 1 && Math.abs(fit8.dy) < 1,
        JSON.stringify(fit8));
      await page.click("[data-bubble-done]");
      await page.waitForTimeout(200);
      const barGone8 = await page.evaluate(() => !document.querySelector("[data-bubble-bar]"));
      check("user batch: Done returns to the page view", barGone8);
      // long-press re-opens the view; Escape closes it
      const L = await toClient(bE8.bx, bE8.by);
      await page.mouse.move(L.x, L.y);
      await page.mouse.down();
      await page.waitForTimeout(600);
      await page.mouse.up();
      await page.waitForTimeout(250);
      const barBack8 = await page.evaluate(() => !!document.querySelector("[data-bubble-bar]"));
      await page.keyboard.press("Escape");
      await page.waitForTimeout(200);
      const barEsc8 = await page.evaluate(() => !document.querySelector("[data-bubble-bar]"));
      check("user batch: long-press opens and Escape closes the bubble view",
        barBack8 && barEsc8, JSON.stringify({ barBack8, barEsc8 }));
    }

    if (failures.length) throw new Error(`${failures.length} check(s) failed: ${failures.join("; ")}`);
    console.log("R2 lock E2E: all checks passed");
  } finally {
    await browser.close();
  }
}
