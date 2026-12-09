/**
 * Repeat-cell builder E2E (DESIGN §3.1 segment stamp): draw a segment in the
 * builder window, pick shape + repeats, create the cell (page-bound), save it
 * to the custom cell-template library, reload it, delete it. Runs against the
 * production build via run.mjs.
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
  console.log(`Repeat-cell E2E browser: ${exe}`);
  const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
  try {
    const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const page = await context.newPage();
    await page.goto(url);
    await page.waitForSelector("#shelf h1");

    // setup: blank book -> editor
    await page.click(".newbook");
    await page.fill(".modal input[type=text]", "Repeat cells");
    await page.click('[data-template="blank"]');
    await page.click("[data-create]");
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.evaluate(() => window.__gpen.viewReset());

    const cellCount = () => page.evaluate(() => {
      const ed = window.__gpen.editor;
      return ed.cellsOf(ed.activePageId).length;
    });

    // ---------- 1. open the builder, draw a wavy segment ----------
    await page.click("[data-repeat-cell]");
    await page.waitForSelector("[data-segment-canvas]");
    check("builder opens with an empty library", (await page.textContent("[data-cell-templates]")).includes("none saved yet"));
    check("create disabled before drawing", await page.isDisabled("[data-create-cell]"));

    const segBox = await (await page.$("[data-segment-canvas]")).boundingBox();
    // pen lift (§6.33): moves without a pressed button must not draw
    await page.mouse.move(segBox.x + 20, segBox.y + 20);
    await page.mouse.move(segBox.x + 120, segBox.y + 90);
    check("button-less moves don't draw (pen lift)", await page.isDisabled("[data-create-cell]"));
    const pts = [[10, 60], [50, 30], [90, 70], [130, 30], [170, 70], [210, 40], [240, 60]];
    const drawSeg = async () => {
      await page.mouse.move(segBox.x + pts[0][0], segBox.y + pts[0][1]);
      await page.mouse.down();
      for (const [x, y] of pts.slice(1)) await page.mouse.move(segBox.x + x, segBox.y + y);
      await page.mouse.up();
    };
    await drawSeg();
    check("segment drawn enables create", await page.isEnabled("[data-create-cell]"));

    // §6.34: sketch area — a second stroke elsewhere starts fresh (no connector);
    // the latest stroke is the segment, earlier strokes stay as faint history
    await page.mouse.move(segBox.x + 30, segBox.y + 90);
    await page.mouse.down();
    await page.mouse.move(segBox.x + 90, segBox.y + 120);
    await page.mouse.move(segBox.x + 150, segBox.y + 95);
    await page.mouse.up();
    check("second stroke is independent (stroke count 2)",
      (await page.getAttribute("[data-segment-canvas]", "data-stroke-count")) === "2");
    check("create still enabled with two strokes", await page.isEnabled("[data-create-cell]"));
    const rotOpts = await page.$$eval("[data-seg-rot] option", (os) => os.map((o) => o.value));
    check("advanced rotation selector offers 0/90/180/270",
      rotOpts.join(",") === "0,90,180,270" && (await page.inputValue("[data-seg-rot]")) === "0",
      rotOpts.join(","));

    // ---------- 2. rect × repeats -> textured long sides, page-bound ----------
    await page.fill("[data-repeats]", "5");
    await page.fill("[data-w]", "800");
    await page.fill("[data-h]", "300");
    const before = await cellCount();
    await page.click("[data-create-cell]");
    await page.waitForSelector("[data-segment-canvas]", { state: "detached" });
    const created = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const cells = ed.cellsOf(ed.activePageId);
      const c = cells[cells.length - 1];
      const xs = c.shape.points.map((p) => p.x), ys = c.shape.points.map((p) => p.y);
      return {
        count: cells.length, kind: c.shape.kind, n: c.shape.points.length,
        x0: Math.min(...xs), y0: Math.min(...ys),
        x1: Math.max(...xs), y1: Math.max(...ys),
      };
    });
    // 5 tiles × 48 samples on all four edges (§6.34: sides carry the rotated segment)
    check("rect cell created with 5× tiles (points = 4·5·48)",
      created.count === before + 1 && created.kind === "freehand" && created.n === 4 * 5 * 48,
      JSON.stringify(created));
    // page-bound: inside the 4% content box (64..1536 × 64..2136)
    check("created cell is page-bound (inside the content margins)",
      created.x0 >= 63 && created.y0 >= 63 && created.x1 <= 1537 && created.y1 <= 2137,
      JSON.stringify(created));

    // ---------- 3. ellipse + polygon variants build without errors ----------
    await page.click("[data-repeat-cell]");
    await page.waitForSelector("[data-segment-canvas]");
    await drawSeg();
    await page.click("[data-kind=ellipse]");
    await page.fill("[data-repeats]", "4");
    await page.click("[data-create-cell]");
    await page.waitForSelector("[data-segment-canvas]", { state: "detached" });
    await page.click("[data-repeat-cell]");
    await page.waitForSelector("[data-segment-canvas]");
    await drawSeg();
    await page.click("[data-kind=polygon]");
    await page.fill("[data-sides]", "5");
    await page.fill("[data-repeats]", "2");
    await page.click("[data-create-cell]");
    await page.waitForSelector("[data-segment-canvas]", { state: "detached" });
    const total = await cellCount();
    check("ellipse + polygon cells created (3 cells total)", total === 3, `count=${total}`);

    // ---------- 3b. edges: top-only tiles the segment end to end (§6.38d) ----------
    await page.click("[data-repeat-cell]");
    await page.waitForSelector("[data-segment-canvas]");
    await drawSeg();
    await page.fill("[data-repeats]", "3");
    const edgesOpts = await page.$$eval("[data-seg-edges] option", (os) => os.map((o) => o.value));
    check("rect builder offers the edges selector (all four / top only)",
      edgesOpts.join(",") === "4,1", edgesOpts.join(","));
    await page.selectOption("[data-seg-edges]", "1");
    await page.click("[data-create-cell]");
    await page.waitForSelector("[data-segment-canvas]", { state: "detached" });
    const topOnly = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const cells = ed.cellsOf(ed.activePageId);
      const c = cells[cells.length - 1];
      const ys = c.shape.points.map((p) => p.y);
      const last = c.shape.points[c.shape.points.length - 1];
      return { n: c.shape.points.length, yMax: Math.max(...ys), lastY: last.y };
    });
    check("top-only tiling: 3×48 samples + straight return (flat bottom)",
      topOnly.n === 3 * 48 + 2 && Math.abs(topOnly.lastY - topOnly.yMax) < 1,
      JSON.stringify(topOnly));

    // ---------- 4. custom template library: save, reload, delete ----------
    await page.click("[data-repeat-cell]");
    await page.waitForSelector("[data-segment-canvas]");
    await page.mouse.move(segBox.x + 10, segBox.y + 30);
    await page.mouse.down();
    await page.mouse.move(segBox.x + 200, segBox.y + 90);
    await page.mouse.up();
    await page.fill("[data-template-name]", "My zigzag");
    await page.click("[data-save-template]");
    await page.waitForSelector("[data-template]");
    check("template saved to the custom library",
      (await page.textContent("[data-template]")).includes("My zigzag"));

    // persists across reload (library store)
    await page.evaluate(() => window.__gpen.editor.saveAll());
    await page.reload();
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.evaluate(() => window.__gpen.viewReset());
    await page.click("[data-repeat-cell]");
    await page.waitForSelector("[data-template]");
    // load it back into the builder
    await page.click("[data-template]");
    const loaded = await page.evaluate(() => ({
      repeats: document.querySelector("[data-repeats]").value,
      msg: document.querySelector("[data-builder-msg]")?.textContent ?? "",
    }));
    check("template loads its spec back into the builder",
      loaded.msg.includes("My zigzag") && loaded.repeats !== "",
      JSON.stringify(loaded));

    await page.click("[data-template-delete]");
    await page.waitForFunction(() =>
      (document.querySelector("[data-cell-templates]")?.textContent ?? "").includes("none saved yet"));
    check("template deleted from the library", true);
  } finally {
    await browser.close();
  }

  if (failures.length) throw new Error(`${failures.length} check(s) failed: ${failures.join("; ")}`);
  console.log("Repeat-cell E2E: all checks passed");
}