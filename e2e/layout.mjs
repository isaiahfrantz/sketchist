/**
 * Centered-composition E2E (DESIGN §6.28): the editor is a centered, width-
 * capped column; the sidebar is a full-height left column and the topbar/
 * toolbar wrap around the drawing area instead of spanning the viewport; the
 * bookshelf column is centered too. §6.30: the tool palette is a collapsible
 * accordion at the sidebar bottom and the bottom bar keeps only undo/redo +
 * view controls. Runs against the production build via run.mjs.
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
  console.log(`Layout E2E browser: ${exe}`);
  const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
  const rects = (page) => page.evaluate(() => {
    const r = (s) => { const el = document.querySelector(s); if (!el) return null;
      const x = el.getBoundingClientRect();
      return { l: Math.round(x.left), r: Math.round(x.right), t: Math.round(x.top), b: Math.round(x.bottom), w: Math.round(x.width), h: Math.round(x.height) }; };
    return { vw: innerWidth, vh: innerHeight, shelf: r("#shelf"), editor: r("#editor"), side: r("#side"), topbar: r("#topbar"), toolbar: r("#toolbar"), main: r("#main") };
  });
  try {
    const ctx = await browser.newContext({ viewport: { width: 2560, height: 1440 } });
    const page = await ctx.newPage();
    await page.goto(url);
    await page.waitForSelector("#shelf h1");

    // ---------- wide screen: centered, capped columns ----------
    const wide = await rects(page);
    check("shelf column centered + capped (1200px)",
      wide.shelf.w === 1200 && wide.shelf.l === (wide.vw - 1200) / 2, JSON.stringify(wide.shelf));

    await page.click(".newbook");
    await page.fill(".modal input[type=text]", "Layout");
    await page.click('[data-template="single"]');
    await page.click("[data-create]");
    await page.waitForSelector("#editor");
    await page.waitForTimeout(300);
    const ed = await rects(page);
    check("editor column centered + capped (1500px, equal margins)",
      ed.editor.w === 1500 && ed.editor.l === (ed.vw - 1500) / 2 && ed.vw - ed.editor.r === ed.editor.l,
      JSON.stringify(ed.editor));
    check("topbar + toolbar wrap the drawing area (start at the sidebar's right edge)",
      ed.topbar.l === ed.side.r && ed.toolbar.l === ed.side.r,
      `side.r=${ed.side.r} topbar.l=${ed.topbar.l} toolbar.l=${ed.toolbar.l}`);
    check("sidebar is a full-height left column",
      ed.side.t === 0 && ed.side.h === ed.vh, JSON.stringify(ed.side));
    check("drawing area sits between the bars, right of the sidebar",
      ed.main.l === ed.side.r && ed.main.t === ed.topbar.b && ed.main.b === ed.toolbar.t,
      JSON.stringify(ed.main));
    const fit = await page.evaluate(() => {
      const c = document.getElementById("view");
      const dpr = window.devicePixelRatio || 1;
      return { cw: c.width, want: Math.round(c.parentElement.clientWidth * dpr) };
    });
    check("drawing canvas still refits the wrap after the reflow", fit.cw === fit.want, JSON.stringify(fit));

    // ---------- §6.30: tool accordion in the sidebar, slim bottom bar ----------
    const acc = await page.evaluate(() => {
      const accEl = document.getElementById("tools-accordion");
      const pen = document.querySelector('[data-tool="core.pen"]');
      const bar = document.getElementById("toolbar");
      return {
        inSide: !!accEl && accEl.parentElement?.id === "side",
        open: !!accEl?.open,
        penInAcc: !!pen && !!accEl?.contains(pen),
        barHasUndo: [...bar.querySelectorAll("button")].some((b) => b.textContent.includes("Undo")),
        barHasView: !!bar.querySelector("[data-view-controls]"),
        barHasTool: !!bar.querySelector("[data-tool]"),
      };
    });
    check("tool accordion lives at the sidebar bottom, open by default",
      acc.inSide && acc.open && acc.penInAcc, JSON.stringify(acc));
    check("bottom bar keeps only undo/redo + view controls",
      acc.barHasUndo && acc.barHasView && !acc.barHasTool, JSON.stringify(acc));
    await page.click("#tools-accordion summary");
    const collapsed = await page.evaluate(() => !document.getElementById("tools-accordion").open
      && document.querySelector('[data-tool="core.pen"]').getBoundingClientRect().height === 0);
    check("accordion collapses (tools hidden)", collapsed);
    await page.click("#tools-accordion summary");
    const reopened = await page.evaluate(() => document.getElementById("tools-accordion").open);
    check("accordion re-opens", reopened);

    // ---------- narrow screen: cap lifts, wrap structure holds ----------
    await page.setViewportSize({ width: 1280, height: 900 });
    await page.waitForTimeout(250);
    const narrow = await rects(page);
    check("narrow viewport: editor fills the width (cap lifts) and controls still wrap",
      narrow.editor.w === narrow.vw && narrow.topbar.l === narrow.side.r,
      JSON.stringify({ ew: narrow.editor.w, vw: narrow.vw, tb: narrow.topbar.l, sr: narrow.side.r }));
    await ctx.close();
  } finally {
    await browser.close();
  }

  if (failures.length) throw new Error(`${failures.length} check(s) failed: ${failures.join("; ")}`);
  console.log("Layout E2E: all checks passed");
}