/**
 * Whole-app rotation E2E (DESIGN §6.27): the ⟳ toggle turns the app root 90°
 * (root fills the viewport exactly, content turns, modals rotate with it, the
 * drawing canvas refits); desktop is upright by default and a fine-pointer
 * resize keeps the manual override; coarse-pointer (tablet) viewports
 * auto-follow the window orientation. Runs against the production build via
 * run.mjs.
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
  console.log(`Rotation E2E browser: ${exe}`);
  const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
  const rot = (page) => page.evaluate(() => document.documentElement.dataset.appRotation);
  try {
    // ---------- desktop: upright default, ⟳ rotates, canvas + modal follow ----------
    const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const page = await ctx.newPage();
    await page.goto(url);
    await page.waitForSelector("#shelf h1");
    check("desktop: upright by default",
      (await rot(page)) === "0" && !(await page.evaluate(() => document.getElementById("root").classList.contains("rotated"))));

    await page.click("[data-rotate-toggle]");
    await page.waitForTimeout(150);
    const geo = await page.evaluate(() => {
      const r = document.getElementById("root").getBoundingClientRect();
      const h1 = document.querySelector("#shelf h1").getBoundingClientRect();
      return { rl: Math.round(r.left), rt: Math.round(r.top), rw: Math.round(r.width), rh: Math.round(r.height),
        h1cx: h1.left + h1.width / 2, vw: innerWidth, vh: innerHeight,
        pressed: document.querySelector("[data-rotate-toggle]").getAttribute("aria-pressed") };
    });
    check("desktop: rotated root fills the viewport exactly",
      geo.rl === 0 && geo.rt === 0 && geo.rw === geo.vw && geo.rh === geo.vh, JSON.stringify(geo));
    check("desktop: content turns (shelf title lands on the right edge)", geo.h1cx > geo.vw * 0.7, `h1cx=${Math.round(geo.h1cx)}`);
    check("desktop: toggle reports pressed state", geo.pressed === "true", `aria-pressed=${geo.pressed}`);

    // back upright, then open the editor for canvas/modal checks
    await page.click("[data-rotate-toggle]");
    await page.waitForTimeout(100);
    await page.click(".newbook");
    await page.fill(".modal input[type=text]", "Rot");
    await page.click('[data-template="single"]');
    await page.click("[data-create]");
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.waitForTimeout(300);

    await page.click("#topbar [data-rotate-toggle]");
    await page.waitForTimeout(300);
    const canvasFit = () => page.evaluate(() => {
      const c = document.getElementById("view");
      const wrap = c.parentElement;
      const dpr = window.devicePixelRatio || 1;
      return { cw: c.width, want: Math.round(wrap.clientWidth * dpr), ch: c.height, wantH: Math.round(wrap.clientHeight * dpr) };
    });
    const cf = canvasFit();
    check("desktop: rotated editor canvas refits its wrap (HiDPI sizing rule)",
      cf.cw === cf.want && cf.ch === cf.wantH, JSON.stringify(cf));
    const modalGeo = await page.evaluate(async () => {
      document.querySelector("[data-export]").click();
      await new Promise((r) => setTimeout(r, 150));
      const m = document.querySelector(".modal-back").getBoundingClientRect();
      const r = document.getElementById("root").getBoundingClientRect();
      return { mw: Math.round(m.width), mh: Math.round(m.height), rw: Math.round(r.width), rh: Math.round(r.height) };
    });
    check("desktop: modal rotates with the app (fills the rotated root, not the viewport)",
      modalGeo.mw === modalGeo.rw && modalGeo.mh === modalGeo.rh, JSON.stringify(modalGeo));
    await page.keyboard.press("Escape");
    await page.click("#topbar [data-rotate-toggle]");
    await page.waitForTimeout(200);
    check("desktop: toggle back returns to upright", (await rot(page)) === "0");

    // fine-pointer resize must NOT drop the manual override
    await page.click("#topbar [data-rotate-toggle]");
    await page.setViewportSize({ width: 768, height: 1024 });
    await page.waitForTimeout(200);
    check("desktop: manual rotation survives a portrait-shaped resize (button is authoritative)",
      (await rot(page)) === "90", `rot=${await rot(page)}`);
    await ctx.close();

    // ---------- tablet viewports auto-follow the window orientation ----------
    for (const [w, h, want] of [[768, 1024, "90"], [1024, 768, "0"]]) {
      const tctx = await browser.newContext({ viewport: { width: w, height: h }, hasTouch: true });
      const tpage = await tctx.newPage();
      await tpage.goto(url);
      await tpage.waitForSelector("#shelf h1");
      await tpage.waitForTimeout(150);
      const tgeo = await tpage.evaluate(() => {
        const r = document.getElementById("root").getBoundingClientRect();
        return { rot: document.documentElement.dataset.appRotation, rw: Math.round(r.width), rh: Math.round(r.height), vw: innerWidth, vh: innerHeight };
      });
      check(`tablet ${w}×${h}: auto rotation = ${want}`, tgeo.rot === want, `rot=${tgeo.rot}`);
      if (want === "90")
        check(`tablet ${w}×${h}: rotated root fills the viewport`, tgeo.rw === tgeo.vw && tgeo.rh === tgeo.vh, JSON.stringify(tgeo));
      await tctx.close();
    }
  // ---------- BUG-01: drawing under 90° rotation lands where the pointer is ----------
  {
    const ctx2 = await browser.newContext({ viewport: { width: 900, height: 1280 } });
    const p2 = await ctx2.newPage();
    await p2.goto(url);
    await p2.waitForSelector("#shelf h1");
    await p2.click(".newbook");
    await p2.fill(".modal input[type=text]", "Rot Draw");
    await p2.click('[data-template="single"]');
    await p2.click("[data-create]");
    await p2.waitForSelector("#editor");
    await p2.waitForFunction(() => !!window.__gpen);
    await p2.evaluate(() => window.__gpen.viewReset());
    await p2.click("[data-rotate-toggle]");
    await p2.waitForTimeout(200);
    check("rotated: toggle engaged for the draw check", (await rot(p2)) === "90");
    // page point (400,600) → canvas-local (view) → client under 90° rotation
    const target = await p2.evaluate(() => {
      const g = window.__gpen;
      const v = g.view;
      const canvas = document.querySelector("#main canvas");
      const r = canvas.getBoundingClientRect();
      const lx = v.ox + 400 * v.scale, ly = v.oy + 600 * v.scale;
      return { cx: r.right - ly, cy: lx + r.top };
    });
    await p2.mouse.move(target.cx, target.cy);
    await p2.mouse.down();
    await p2.mouse.move(target.cx + 30, target.cy, { steps: 4 });
    await p2.mouse.up();
    await p2.waitForTimeout(150);
    const ink = await p2.evaluate(() => {
      const g = window.__gpen.editor.surface.page.grid;
      const a = g.getPixel(400, 600);
      return a ? a[3] : 0;
    });
    check("rotated: stroke lands at the touched page point", ink > 0, `alpha=${ink}`);
    await ctx2.close();
  }

  } finally {
    await browser.close();
  }

  if (failures.length) throw new Error(`${failures.length} check(s) failed: ${failures.join("; ")}`);
  console.log("Rotation E2E: all checks passed");
}