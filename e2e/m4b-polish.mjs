/**
 * M4 tail E2E — lettering presets, balloon recolor, clipboard across
 * drawings: select-mode rect -> copy/cut -> paste into another page AND a
 * cell canvas; object clipboard page->page; Ctrl+S save.
 *
 * Canvas-local coords; initial view scale 0.35 offset (20,20).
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
  console.log(`M4b E2E browser: ${exe}`);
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
    const frame = () => page.evaluate(() => window.__gpen.drawFrame());
    const objects = () => page.evaluate(() => {
      const ed = window.__gpen.editor;
      return JSON.parse(JSON.stringify(ed.objectsOf(ed.activePageId)));
    });
    const status = () => page.textContent("#status");
    const drag = (pts) => page.evaluate((pts) => {
      const canvas = document.getElementById("view");
      const rect = canvas.getBoundingClientRect();
      const ev = (type, i, last) => new PointerEvent(type, {
        pointerId: 21, pointerType: "pen", isPrimary: true, button: 0,
        buttons: last ? 0 : 1, pressure: last ? 0 : 0.5,
        clientX: rect.left + pts[i][0], clientY: rect.top + pts[i][1],
        bubbles: true, cancelable: true,
      });
      canvas.dispatchEvent(ev("pointerdown", 0, false));
      for (let i = 1; i < pts.length; i++) canvas.dispatchEvent(ev("pointermove", i, i === pts.length - 1));
      canvas.dispatchEvent(ev("pointerup", pts.length - 1, true));
    }, pts);
    const moveOnly = (x, y) => page.evaluate(([x, y]) => {
      const canvas = document.getElementById("view");
      const rect = canvas.getBoundingClientRect();
      canvas.dispatchEvent(new PointerEvent("pointermove", {
        pointerId: 22, pointerType: "mouse", isPrimary: true, buttons: 0,
        clientX: rect.left + x, clientY: rect.top + y, bubbles: true, cancelable: true,
      }));
    }, [x, y]);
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
      const c = document.getElementById("view"); const r = c.getBoundingClientRect();
      const ev = (t, b) => new PointerEvent(t, { pointerId: 8, pointerType: "mouse", isPrimary: true, button: 0, buttons: b, pressure: 0, clientX: r.left + x, clientY: r.top + y, bubbles: true, cancelable: true });
      c.dispatchEvent(ev("pointerdown", 1)); c.dispatchEvent(ev("pointerup", 0));
    }, [x, y]);

    // ---------- setup ----------
    await page.click(".newbook");
    await page.fill(".modal input[type=text]", "M4b Polish");
    await page.click('[data-template="single"]');
    await page.click("[data-create]");
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.evaluate(() => window.__gpen.viewReset());
    await stroke(line(S(300, 300), S(400, 360)));
    await frame();
    const inkBefore = await ink(100, 100, 190, 175);
    check("page 1 has ink", inkBefore > 50, `got ${inkBefore}`);

    // ---------- 1. select mode: rect + cut ----------
    await page.click("[data-select-mode]");
    check("select mode button works",
      (await page.evaluate(() => window.__gpen.editor.mode)) === "select");
    await drag([S(260, 260), S(350, 330), S(440, 400)]);
    const sel = await page.evaluate(() => window.__gpen.editor.selectionRect);
    check("rect selection recorded", sel && sel.w > 100 && sel.h > 100, JSON.stringify(sel));
    await page.keyboard.press("Control+c");
    await page.waitForFunction(() => document.querySelector("#msg")?.textContent === "copied", null, { timeout: 3000 });
    check("Ctrl+C copies the selection", true);
    await page.keyboard.press("Control+x");
    await page.waitForFunction(() => document.querySelector("#msg")?.textContent === "cut", null, { timeout: 3000 });
    await tap(...S(1200, 1900)); // tap empty space -> clears the selection (its highlight would count as ink)
    await frame();
    const inkAfterCut = await ink(100, 100, 190, 175);
    check("Ctrl+X cut erases the region", inkAfterCut === 0, `got ${inkAfterCut}`);

    // ---------- 2. paste into page 2 (new drawing) ----------
    await page.evaluate(() => {
      const b = [...document.querySelectorAll("button")].find((x) => x.textContent.includes("Duplicate"));
      b.click();
    });
    await page.waitForTimeout(400);
    await page.evaluate(() => window.__gpen.drawFrame());
    await moveOnly(...S(1000, 1000)); // set the paste cursor hint
    await page.keyboard.press("Control+v");
    await page.waitForFunction(() => document.querySelector("#msg")?.textContent === "pasted", null, { timeout: 3000 });
    await frame();
    // pasted centered on the hint: page (910..1090, 930..1070) -> screen (338..402, 345..395)
    const inkP2 = await ink(330, 338, 410, 402);
    check("paste lands in page 2 at the cursor", inkP2 > 30, `got ${inkP2}`);

    // ---------- 3. paste into a cell canvas ----------
    await page.click("[data-letter-mode]"); // leave select mode first
    await page.evaluate(() => {
      const b = [...document.querySelectorAll("button")].find((x) => x.textContent.includes("Cells"));
      b.click();
    });
    const [ox, oy] = await page.evaluate(() => {
      const r = document.getElementById("view").getBoundingClientRect();
      return [r.left, r.top];
    });
    await page.mouse.dblclick(ox + S(400, 400)[0], oy + S(400, 400)[1]);
    await page.waitForFunction(() => window.__gpen.editor.surface.kind === "cell");
    await moveOnly(...S(1000, 1000));
    await page.keyboard.press("Control+v");
    await page.waitForFunction(() => document.querySelector("#msg")?.textContent === "pasted", null, { timeout: 3000 });
    await frame();
    const inkCell = await ink(330, 338, 410, 402);
    check("paste lands in the cell canvas", inkCell > 30, `got ${inkCell}`);
    await page.evaluate(() => {
      const b = [...document.querySelectorAll("button")].find((x) => x.textContent.includes("Back to page"));
      b.click();
    });
    await page.waitForFunction(() => window.__gpen.editor.surface.kind === "page");

    // ---------- 4. object clipboard: page 2 -> page 1 ----------
    await page.click("[data-letter-mode]");
    await page.click("[data-add-balloon]");
    const objsP2 = await objects();
    check("balloon added on page 2", objsP2.length === 1 && objsP2[0].kind === "balloon");
    await tap(...S(800, 1080)); // select it (center of the default balloon)
    await page.keyboard.press("Control+c");
    await page.waitForFunction(() => document.querySelector("#msg")?.textContent === "copied", null, { timeout: 3000 });
    check("object copy works", true);
    // open page 1 via its thumbnail
    await page.evaluate(() => {
      const thumbs = [...document.querySelectorAll("[data-page-id]")];
      thumbs[0].click();
    });
    await page.waitForTimeout(400);
    await page.click("[data-letter-mode]"); // openPage resets to draw mode
    const objsP1Before = (await objects()).length;
    await moveOnly(...S(800, 1080));
    await page.keyboard.press("Control+v");
    await page.waitForFunction(() =>
      (document.querySelector("#msg")?.textContent ?? "").startsWith("pasted"), null, { timeout: 3000 });
    await frame();
    const objsP1 = await objects();
    check("object pasted into page 1 with a fresh id",
      objsP1.length === objsP1Before + 1 && objsP1.some((o) => o.kind === "balloon" && o.id !== objsP2[0].id),
      JSON.stringify(objsP1.map((o) => ({ kind: o.kind, id: o.id, x: o.x, y: o.y }))));
    // pasted at +40 offset: page (640..1040, 1000..1240) -> screen (244..384, 370..454)
    const balloonInk = await ink(244, 370, 384, 454);
    check("pasted balloon renders on page 1", balloonInk > 100, `got ${balloonInk}`);

    // ---------- 4b. vector undo: move the balloon, undo, redo ----------
    const preMove = (await objects()).find((o) => o.kind === "balloon");
    await drag([S(preMove.x + preMove.w / 2, preMove.y + preMove.h / 2),
      S(preMove.x + preMove.w / 2 + 80, preMove.y + preMove.h / 2 + 40)]);
    const movedBalloon = (await objects()).find((o) => o.kind === "balloon");
    check("balloon drag moves it", Math.abs(movedBalloon.x - preMove.x) > 50,
      `x ${preMove.x} -> ${movedBalloon.x}`);
    await page.keyboard.press("Control+z"); // letter mode -> vector undo
    await page.waitForTimeout(250);
    const undoneBalloon = (await objects()).find((o) => o.kind === "balloon");
    check("Ctrl+Z undoes the balloon move",
      Math.abs(undoneBalloon.x - preMove.x) < 0.01 && Math.abs(undoneBalloon.y - preMove.y) < 0.01,
      `x=${undoneBalloon.x} (want ${preMove.x})`);
    await page.keyboard.press("Control+Shift+z");
    await page.waitForTimeout(250);
    const redoneBalloon = (await objects()).find((o) => o.kind === "balloon");
    check("Ctrl+Shift+Z redoes the move", Math.abs(redoneBalloon.x - movedBalloon.x) < 0.01,
      `x=${redoneBalloon.x} (want ${movedBalloon.x})`);
    // put it back for the later checks
    await page.keyboard.press("Control+z");
    await page.waitForTimeout(250);

    // ---------- 5. lettering presets ----------
    await tap(...S(840, 1120)); // select the pasted balloon (offset center)
    const selId = await page.evaluate(() => window.__gpen.editor.selectedObjectId);
    check("pasted balloon selectable", !!selId);
    await page.click('[data-preset="sfx"]');
    const styled = await page.evaluate((id) => {
      const ed = window.__gpen.editor;
      const o = ed.objectsOf(ed.activePageId).find((x) => x.id === id);
      return o ? { bold: o.text.bold, caps: o.text.allCaps, outline: !!o.text.outline, size: o.text.fontSize } : null;
    }, selId);
    check("SFX preset restyles the lettering",
      !!styled && styled.bold && styled.caps && styled.outline && styled.size > 42,
      JSON.stringify(styled));
    await frame();

    // ---------- 6. balloon recolor ----------
    await page.fill("[data-fill-color]", "#ff0000");
    const recolored = await page.evaluate((id) => {
      const ed = window.__gpen.editor;
      const o = ed.objectsOf(ed.activePageId).find((x) => x.id === id);
      return o && o.kind === "balloon" ? o.fillColor : null;
    }, selId);
    check("fill color control updates the balloon",
      !!recolored && recolored.r === 255 && recolored.g === 0 && recolored.b === 0,
      JSON.stringify(recolored));
    await frame();
    const redFill = await redInk(244, 370, 384, 454);
    check("red fill renders", redFill > 50, `got ${redFill}`);

    // ---------- 7. Ctrl+S saves ----------
    await page.evaluate(() => {
      const el = document.activeElement;
      if (el instanceof HTMLElement) el.blur(); // leave the color input, else the INPUT guard swallows Ctrl+S
    });
    await page.keyboard.press("Control+s");
    await page.waitForFunction(() => document.querySelector("#status")?.textContent === "saved", null, { timeout: 5000 });
    check("Ctrl+S saves", true);

    // ---------- 8. raster undo regression (draw mode keeps tile-diff History) ----------
    await page.evaluate(() => {
      const b = [...document.querySelectorAll("button")].find((x) => x.textContent.includes("Draw"));
      b.click();
    });
    await stroke(line(S(1200, 400), S(1300, 440)));
    await frame();
    const rasterInk = await ink(400, 120, 490, 180);
    check("draw-mode stroke renders", rasterInk > 30, `got ${rasterInk}`);
    await page.keyboard.press("Control+z");
    await frame();
    const rasterUndone = await ink(400, 120, 490, 180);
    check("Ctrl+Z undoes the raster stroke (draw mode)", rasterUndone === 0, `got ${rasterUndone}`);
    await page.keyboard.press("Control+Shift+z");
    await frame();
    const rasterRedone = await ink(400, 120, 490, 180);
    check("Ctrl+Shift+Z redoes the raster stroke", rasterRedone > 30, `got ${rasterRedone}`);
  } finally {
    await browser.close();
  }

  if (failures.length) throw new Error(`${failures.length} check(s) failed: ${failures.join("; ")}`);
  console.log("M4b E2E: all checks passed");
}
