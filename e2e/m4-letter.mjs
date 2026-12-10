/**
 * M4 E2E — lettering (DESIGN §3.2): letter mode, balloon add/edit/move/
 * resize/tail-anchor, inline text editing, transparent fill, contain-in-cell,
 * text objects, persistence across reload, Delete removal.
 *
 * Canvas-local coordinates; initial view = scale 0.35, offset (20,20).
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
  console.log(`M4 E2E browser: ${exe}`);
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
    const frame = () => page.evaluate(() => window.__gpen.drawFrame());
    /** pointer drag through canvas-local points */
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
    const objects = () => page.evaluate(() => {
      const ed = window.__gpen.editor;
      return JSON.parse(JSON.stringify(ed.objectsOf(ed.activePageId)));
    });
    const selectedId = () => page.evaluate(() => window.__gpen.editor.selectedObjectId);
    const dblclick = async (x, y) => {
      const [ox, oy] = await page.evaluate(() => {
        const r = document.getElementById("view").getBoundingClientRect();
        return [r.left, r.top];
      });
      await page.mouse.dblclick(ox + x, oy + y);
    };

    // ---------- setup ----------
    await page.click(".newbook");
    await page.fill(".modal input[type=text]", "M4 Letter");
    await page.click('[data-template="single"]');
    await page.click("[data-create]");
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.evaluate(() => window.__gpen.viewReset());
    await page.click("[data-letter-mode]");

    // ---------- 1. add a balloon ----------
    await page.click("[data-add-balloon]");
    let objs = await objects();
    const selAfterAdd = await selectedId();
    check("balloon added + selected", objs.length === 1 && objs[0].kind === "balloon" && selAfterAdd === objs[0].id);
    const b0 = objs[0];
    check("balloon defaults (opaque, pointed tail, all-caps)",
      b0.fillMode === "opaque" && b0.tail?.style === "pointed" && b0.text.allCaps === true);
    await frame();
    const balloonInk = await ink(230, 350, 380, 460);
    check("balloon renders on the page", balloonInk > 50, `got ${balloonInk}`);

    // ---------- 1b. bubbles live above cells and may cross their edges (§6.38g) ----------
    // the template cell spans the content box (right edge 1536): drag the
    // balloon right so it straddles that edge, centre still inside
    await drag([S(b0.x + b0.w / 2, b0.y + b0.h / 2), S(b0.x + b0.w / 2 + 700, b0.y + b0.h / 2)]);
    await frame();
    const straddle = await page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => {
      const canvas = document.getElementById("view");
      const dpr = window.devicePixelRatio || 1;
      const ctx = canvas.getContext("2d");
      const at = (px, py) => {
        const d = ctx.getImageData(Math.round((20 + 0.35 * px) * dpr), Math.round((20 + 0.35 * py) * dpr), 1, 1).data;
        return [d[0], d[1], d[2]];
      };
      // pure white = the opaque balloon fill (paper is 244,241,234; the cell
      // border is near-black). (1560,1080) is outside the cell but inside the
      // page (the page outline at x=1600 strokes over everything); (1536,1080)
      // sits on the cell's right border — both inside the moved balloon.
      resolve({ outside: at(1560, 1080), over: at(1536, 1080) });
    }))));
    check("a bubble renders outside the cell it straddles",
      straddle.outside[0] > 250 && straddle.outside[1] > 250 && straddle.outside[2] > 250,
      JSON.stringify(straddle.outside));
    check("a bubble draws above the cell border",
      straddle.over[0] > 250 && straddle.over[1] > 250 && straddle.over[2] > 250,
      JSON.stringify(straddle.over));
    // put the balloon back where the sections below expect it
    await drag([S(b0.x + b0.w / 2 + 700, b0.y + b0.h / 2), S(b0.x + b0.w / 2, b0.y + b0.h / 2)]);
    await frame();

    // ---------- 2. inline text editing ----------
    // dblclick on the balloon opens the bubble view; a second dblclick
    // inside it edits the lettering in place
    await dblclick(...S(b0.x + b0.w / 2, b0.y + b0.h / 2));
    await page.waitForSelector("[data-bubble-bar]");
    await dblclick(...S(b0.x + b0.w / 2, b0.y + b0.h / 2));
    await page.waitForSelector("[data-text-edit]");
    await page.fill("[data-text-edit]", "hi there");
    await page.keyboard.press("Enter");
    await page.waitForSelector("[data-text-edit]", { state: "detached" });
    await page.click("[data-bubble-done]");
    await page.waitForTimeout(150);
    objs = await objects();
    check("double-click edits lettering", objs[0].text.content === "hi there", objs[0].text.content);
    await frame();
    const textInk = await ink(250, 370, 360, 440);
    check("lettering renders inside the balloon", textInk > 50, `got ${textInk}`);

    // ---------- 3. move the balloon ----------
    const before = await objects();
    const c0 = S(before[0].x + before[0].w / 2, before[0].y + before[0].h / 2);
    await drag([c0, [c0[0] + 60, c0[1] + 20], [c0[0] + 120, c0[1] + 40]]); // screen-space deltas
    objs = await objects();
    const dxe = objs[0].x - before[0].x, dye = objs[0].y - before[0].y;
    check("drag moves the balloon", Math.abs(dxe - 120 / 0.35) < 3 && Math.abs(dye - 40 / 0.35) < 3,
      `dx=${dxe.toFixed(1)} dy=${dye.toFixed(1)}`);

    // ---------- 4. tail anchor drag ----------
    const anchorBefore = (await objects())[0].tail.anchor;
    const a0 = S(anchorBefore.x, anchorBefore.y);
    await drag([a0, [a0[0], a0[1] + 60]]); // screen-space delta
    objs = await objects();
    check("tail anchor drags", Math.abs(objs[0].tail.anchor.y - (anchorBefore.y + 60 / 0.35)) < 3,
      `y: ${anchorBefore.y} -> ${objs[0].tail.anchor.y}`);

    // ---------- 5. corner resize ----------
    objs = await objects();
    const corner = S(objs[0].x + objs[0].w, objs[0].y + objs[0].h); // bottom-right (rotation 0)
    await drag([corner, [corner[0] + 60, corner[1] + 40]]);
    objs = await objects();
    check("corner handle resizes the balloon",
      objs[0].w > before[0].w + 100 && objs[0].h > before[0].h + 60,
      `w ${before[0].w} -> ${objs[0].w}, h ${before[0].h} -> ${objs[0].h}`);

    // ---------- 6. transparent fill + tail style + contain-in-cell ----------
    await page.selectOption("[data-fill-mode]", "transparent");
    await page.selectOption("[data-tail-style]", "thought");
    await page.check("[data-contain]");
    objs = await objects();
    check("fill/tail/contain controls update the balloon",
      objs[0].fillMode === "transparent" && objs[0].tail.style === "thought" && objs[0].containInCell === true);
    await frame();
    // balloon has moved+resized since section 1 — measure its CURRENT box
    const bb = [20 + 0.35 * objs[0].x - 10, 20 + 0.35 * objs[0].y - 10,
      20 + 0.35 * (objs[0].x + objs[0].w) + 10, 20 + 0.35 * (objs[0].y + objs[0].h) + 10];
    const transparentInk = await ink(bb[0], bb[1], bb[2], bb[3]);
    check("transparent fill still renders border+lettering", transparentInk > 50, `got ${transparentInk}`);

    // ---------- 7. text object ----------
    await page.click("[data-add-text]");
    objs = await objects();
    const txt = objs.find((o) => o.kind === "text");
    check("text object added + selected", !!txt && (await selectedId()) === txt.id);
    // the caption may be a bubble child: dblclick its WORLD centre
    const wc7 = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const objs = ed.objectsOf(ed.activePageId);
      const t = objs.find((o) => o.kind === "text");
      const b = t.parent ? objs.find((o) => o.id === t.parent.id) : null;
      return b ? { x: b.x + b.w / 2 + t.parent.dx, y: b.y + b.h / 2 + t.parent.dy }
               : { x: t.x + t.w / 2, y: t.y + t.h / 2 };
    });
    await dblclick(...S(wc7.x, wc7.y));
    await page.waitForSelector("[data-text-edit]");
    await page.fill("[data-text-edit]", "note");
    await page.keyboard.press("Enter");
    await page.waitForSelector("[data-text-edit]", { state: "detached" });
    objs = await objects();
    const txt2 = objs.find((o) => o.kind === "text");
    check("text object edits + re-measures", txt2.text.content === "note" && txt2.w > 0 && txt2.h > 0,
      JSON.stringify({ w: txt2.w, h: txt2.h }));
    // move the text to a clear area (below the balloon, still inside the cell)
    await drag([S(txt2.x + txt2.w / 2, txt2.y + txt2.h / 2), S(300, 1900)]);
    objs = await objects();
    const txt3 = objs.find((o) => o.kind === "text");
    check("text object drags (center lands on target)",
      Math.abs(txt3.x + txt3.w / 2 - 300) < 30 && Math.abs(txt3.y + txt3.h / 2 - 1900) < 30,
      `center=(${(txt3.x + txt3.w / 2).toFixed(0)},${(txt3.y + txt3.h / 2).toFixed(0)})`);
    await frame();
    const captionInk = await ink(60, 620, 220, 720);
    check("text object renders", captionInk > 20, `got ${captionInk}`);

    // ---------- 8. persistence across reload ----------
    await page.evaluate(() => window.__gpen.editor.saveAll());
    await page.waitForTimeout(300);
    await page.reload();
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.evaluate(() => window.__gpen.viewReset());
    objs = await objects();
    const balloon = objs.find((o) => o.kind === "balloon");
    const textObj = objs.find((o) => o.kind === "text");
    check("objects persist across reload",
      objs.length === 2 && !!balloon && !!textObj &&
      balloon.text.content === "hi there" && balloon.fillMode === "transparent" &&
      balloon.tail?.style === "thought" && balloon.containInCell === true &&
      textObj.text.content === "note",
      JSON.stringify(objs.map((o) => ({ kind: o.kind, content: o.text.content }))));
    await frame();
    const bb2 = [20 + 0.35 * balloon.x - 10, 20 + 0.35 * balloon.y - 10,
      20 + 0.35 * (balloon.x + balloon.w) + 10, 20 + 0.35 * (balloon.y + balloon.h) + 10];
    const restoredInk = await ink(bb2[0], bb2[1], bb2[2], bb2[3]);
    check("balloon renders after reload", restoredInk > 50, `got ${restoredInk}`);

    // ---------- 9. Delete removes objects ----------
    await page.click("[data-letter-mode]");
    await drag([S(balloon.x + balloon.w / 2, balloon.y + balloon.h / 2)]); // tap = select
    await page.keyboard.press("Delete");
    objs = await objects();
    check("Delete removes the selected balloon", objs.length === 1 && objs[0].kind === "text",
      JSON.stringify(objs.map((o) => o.kind)));
    const wc9 = await page.evaluate(() => {
      const ed = window.__gpen.editor;
      const objs = ed.objectsOf(ed.activePageId);
      const t = objs.find((o) => o.kind === "text");
      const b = t.parent ? objs.find((o) => o.id === t.parent.id) : null;
      return b ? { x: b.x + b.w / 2 + t.parent.dx, y: b.y + b.h / 2 + t.parent.dy }
               : { x: t.x + t.w / 2, y: t.y + t.h / 2 };
    });
    await drag([S(wc9.x, wc9.y)]);
    await page.keyboard.press("Delete");
    objs = await objects();
    check("Delete removes the text object", objs.length === 0);
  // ---------- 9. §6.38h: a bubble click jumps to Letter with the gesture ----------
  await page.click("[data-add-balloon]"); // earlier sections deleted theirs
  await page.waitForTimeout(150);
  await page.click("text=✏️ Draw");
  const beforeH = await objects();
  await drag([S(beforeH[0].x + beforeH[0].w / 2, beforeH[0].y + beforeH[0].h / 2),
    S(beforeH[0].x + beforeH[0].w / 2 + 100, beforeH[0].y + beforeH[0].h / 2 + 60)]);
  await page.waitForTimeout(150);
  const afterH = await objects();
  const modeH = await page.evaluate(() => window.__gpen.editor.mode);
  check("clicking a bubble in Draw mode jumps to Letter and moves it",
    modeH === "letter"
    && Math.abs(afterH[0].x - beforeH[0].x - 100) < 2
    && Math.abs(afterH[0].y - beforeH[0].y - 60) < 2,
    JSON.stringify({ modeH, dx: afterH[0].x - beforeH[0].x, dy: afterH[0].y - beforeH[0].y }));
  // lettering is a child of the bubble: corner-resize scales the font.
  // select the balloon explicitly — a centred caption now sits over the body
  await page.evaluate(() => {
    const ed = window.__gpen.editor;
    const b = ed.objectsOf(ed.activePageId).find((o) => o.kind === "balloon");
    ed.selectedObjectId = b.id;
  });
  const fs0 = afterH[0].text?.fontSize;
  await drag([S(afterH[0].x + afterH[0].w, afterH[0].y + afterH[0].h),
    S(afterH[0].x + afterH[0].w + afterH[0].w * 0.5, afterH[0].y + afterH[0].h + afterH[0].h * 0.25)]);
  await page.waitForTimeout(150);
  const afterR = await objects();
  const fs1 = afterR[0].text?.fontSize;
  check("resize scales the bubble's lettering with it",
    fs1 > fs0 * 1.2, `fontSize ${fs0} -> ${fs1}`);

  // ---------- 10. §6.38i: text is a child of the bubble ----------
  const textCenterNow = () => page.evaluate(() => {
    const ed = window.__gpen.editor;
    const objs = ed.objectsOf(ed.activePageId);
    const t = objs.find((o) => o.kind === "text");
    if (!t.parent) return { x: t.x + t.w / 2, y: t.y + t.h / 2 };
    const b = objs.find((o) => o.id === t.parent.id);
    const cx = b.x + b.w / 2, cy = b.y + b.h / 2;
    const cos = Math.cos(b.rotation), sin = Math.sin(b.rotation);
    return { x: cx + t.parent.dx * cos - t.parent.dy * sin, y: cy + t.parent.dx * sin + t.parent.dy * cos };
  });
  await page.click("[data-add-text]");
  await page.waitForTimeout(150);
  let objs10 = await objects();
  const bal10 = objs10.find((o) => o.kind === "balloon");
  const far = { x: bal10.x + bal10.w + 300, y: bal10.y + bal10.h + 300 };
  const cText0 = await textCenterNow();
  // drag clear of the bubble first: a child detaches, a free text just moves
  await drag([S(cText0.x, cText0.y), S(far.x, far.y)]);
  await page.waitForTimeout(150);
  const free10 = (await objects()).find((o) => o.kind === "text");
  check("dragging a text clear of the bubble leaves it free", !free10.parent,
    JSON.stringify(free10.parent ?? null));
  // drop it back in: it parents to the bubble
  const bal11 = (await objects()).find((o) => o.kind === "balloon");
  await drag([S(free10.x + free10.w / 2, free10.y + free10.h / 2),
    S(bal11.x + bal11.w / 2, bal11.y + bal11.h / 2)]);
  await page.waitForTimeout(150);
  const child10 = (await objects()).find((o) => o.kind === "text");
  check("dropping a text into a bubble parents it to the bubble",
    !!child10.parent && child10.parent.id === bal11.id, JSON.stringify(child10.parent ?? null));
  // moving the bubble carries the child text — grab the bubble clear of the
  // child (the child sits mid-bubble and would take the pointer first)
  const cB = await textCenterNow();
  const bal12 = (await objects()).find((o) => o.kind === "balloon");
  await drag([S(bal12.x + 60, bal12.y + bal12.h / 2),
    S(bal12.x + 60 + 120, bal12.y + bal12.h / 2 + 80)]);
  await page.waitForTimeout(150);
  const cA = await textCenterNow();
  check("moving the bubble carries its child text",
    Math.abs(cA.x - cB.x - 120) < 2 && Math.abs(cA.y - cB.y - 80) < 2,
    JSON.stringify({ cB, cA }));
  // resizing the bubble scales the child text
  const bal13 = (await objects()).find((o) => o.kind === "balloon");
  const fsC0 = (await objects()).find((o) => o.kind === "text").text.fontSize;
  await drag([S(bal13.x + bal13.w, bal13.y + bal13.h),
    S(bal13.x + bal13.w + bal13.w * 0.5, bal13.y + bal13.h)]);
  await page.waitForTimeout(150);
  const after10 = await objects();
  const fsC1 = after10.find((o) => o.kind === "text").text.fontSize;
  const bal14 = after10.find((o) => o.kind === "balloon");
  check("resizing the bubble scales its child text",
    fsC1 > fsC0 * 1.2, `fs ${fsC0} -> ${fsC1}, balloon w ${bal13.w} -> ${bal14.w}, parent ${JSON.stringify(after10.find((o) => o.kind === "text").parent ?? null)}`);

  } finally {
    await browser.close();
  }

  if (failures.length) throw new Error(`${failures.length} check(s) failed: ${failures.join("; ")}`);
  console.log("M4 E2E: all checks passed");
}
