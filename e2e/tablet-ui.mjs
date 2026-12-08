/**
 * Tablet-UI E2E — DESIGN §6.26 quick wins: viewport zoom unlocked +
 * viewport-fit=cover, safe-area CSS present, 44px coarse-pointer touch
 * targets, topbar overflow menu below 64rem, non-color active cue, and
 * touch-only book delete. Touch emulation via CDP flips (pointer: coarse).
 *
 * Check order: desktop (fine pointer, 1280x900) first, then touch emulation
 * + iPad-Mini-portrait-ish viewport (800x1180).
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
  console.log(`Tablet-UI E2E browser: ${exe}`);
  const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
  try {
    const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const page = await context.newPage();
    await page.goto(url);
    await page.waitForSelector("#shelf h1");

    // ---------- 1. viewport meta + safe-area CSS (built asset) ----------
    const html = await page.evaluate(() => fetch(location.href).then((r) => r.text()));
    const vp = html.match(/<meta name="viewport" content="([^"]+)"/)?.[1] ?? "";
    check("viewport meta: zoom unlocked + viewport-fit=cover",
      vp.includes("viewport-fit=cover") && !vp.includes("user-scalable=no") && !vp.includes("maximum-scale"),
      vp);
    check("built page carries safe-area insets",
      html.includes("safe-area-inset-top") && html.includes("safe-area-inset-bottom"));

    // ---------- setup: a book ----------
    await page.click(".newbook");
    await page.fill(".modal input[type=text]", "Tablet UI");
    await page.click('[data-template="single"]');
    await page.click("[data-create]");
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);

    // ---------- 2. desktop (fine pointer): inline ops, compact buttons ----------
    const desk = await page.evaluate(() => ({
      inlineShown: [...document.querySelectorAll(".pageops-inline button")].every((b) => b.getClientRects().length > 0),
      overflowHidden: getComputedStyle(document.querySelector("[data-overflow-menu]")).display === "none",
      toolH: document.querySelector('[data-tool="core.pen"]').getBoundingClientRect().height,
    }));
    check("desktop: inline page ops shown, overflow menu hidden", desk.inlineShown && desk.overflowHidden,
      JSON.stringify(desk));
    check("desktop: tool buttons stay compact (<44px — coarse sizing is scoped)", desk.toolH < 44,
      `h=${desk.toolH}`);

    // ---------- 3. active cue is not color-only ----------
    await page.evaluate(() => {
      const b = [...document.querySelectorAll("button")].find((x) => x.textContent.includes("Cells"));
      b.click();
    });
    const active = await page.evaluate(() => {
      const b = [...document.querySelectorAll("button")].find((x) => x.classList.contains("active") && x.textContent.includes("Cells"));
      if (!b) return null;
      const cs = getComputedStyle(b);
      return { shadow: cs.boxShadow, weight: cs.fontWeight };
    });
    check("active mode button: inset ring + bold (non-color cue)",
      !!active && active.shadow.includes("inset") && Number(active.weight) >= 600,
      JSON.stringify(active));
    await page.evaluate(() => {
      const b = [...document.querySelectorAll("button")].find((x) => x.textContent.includes("Draw"));
      b.click();
    });

    // ---------- 4. touch emulation + tablet-portrait viewport ----------
    const cdp = await context.newCDPSession(page);
    await cdp.send("Emulation.setTouchEmulationEnabled", { enabled: true, maxTouchPoints: 5 });
    await page.setViewportSize({ width: 800, height: 1180 });
    await page.waitForTimeout(200);
    check("touch emulation flips pointer to coarse",
      await page.evaluate(() => matchMedia("(pointer: coarse)").matches));
    const touch = await page.evaluate(() => ({
      toolH: document.querySelector('[data-tool="core.pen"]')?.getBoundingClientRect().height ?? 0,
      topbarH: document.getElementById("topbar").getBoundingClientRect().height,
      toolbarH: document.getElementById("toolbar").getBoundingClientRect().height,
      inlineHidden: [...document.querySelectorAll(".pageops-inline button")].every((b) => b.getClientRects().length === 0),
      overflowShown: getComputedStyle(document.querySelector("[data-overflow-menu]")).display !== "none",
    }));
    check("touch: toolbar tool button >=44px", touch.toolH >= 44, `h=${touch.toolH}`);
    check("touch: topbar + toolbar >=56px (room for 44px targets + safe area)",
      touch.topbarH >= 56 && touch.toolbarH >= 56, JSON.stringify(touch));
    check("narrow viewport (800px): overflow menu replaces inline ops",
      touch.overflowShown && touch.inlineHidden, JSON.stringify(touch));

    // ---------- 5. overflow menu works ----------
    await page.click("[data-overflow-toggle]");
    await page.waitForSelector(".overflow-panel button", { state: "visible" });
    await page.evaluate(() => {
      const b = [...document.querySelectorAll(".overflow-panel button")].find((x) => x.textContent.includes("Template…"));
      b.click();
    });
    await page.waitForSelector(".modal");
    const modalTitle = await page.textContent(".modal h2");
    check("overflow menu: Template… opens the template modal",
      (modalTitle || "").includes("template"), modalTitle ?? "");
    await page.mouse.click(8, 8); // backdrop click closes the modal
    await page.waitForSelector(".modal", { state: "detached" });

    // ---------- 6. book delete is touch-reachable ----------
    await page.click("#topbar button"); // ← Library
    await page.waitForSelector("#shelf h1");
    const delOpacity = await page.evaluate(() =>
      getComputedStyle(document.querySelector(".book .del")).opacity);
    check("shelf (touch): book delete always visible (no hover needed)", delOpacity === "1",
      `opacity=${delOpacity}`);

    // ---------- 7. HiDPI (dpr=2): canvas must fit its wrap, toolbar reachable ----------
    // Regression: canvas attribute size = clientSize×dpr; without explicit CSS
    // width/height the replaced element used the intrinsic size and overflowed
    // the wrap, painting over the bottom toolbar on scaled displays.
    const hidpiCtx = await browser.newContext({ viewport: { width: 1280, height: 900 }, deviceScaleFactor: 2 });
    const hp = await hidpiCtx.newPage();
    await hp.goto(url);
    await hp.waitForSelector("#shelf h1");
    await hp.click(".newbook");
    await hp.fill(".modal input[type=text]", "HiDPI");
    await hp.click('[data-template="single"]');
    await hp.click("[data-create]");
    await hp.waitForSelector("#editor");
    await hp.waitForFunction(() => !!window.__gpen);
    const hidpi = await hp.evaluate(() => {
      const view = document.getElementById("view").getBoundingClientRect();
      const wrap = document.getElementById("canvasWrap").getBoundingClientRect();
      const toolbar = document.getElementById("toolbar").getBoundingClientRect();
      // hit-test the center of a visible toolbar button: the canvas must NOT
      // be on top. (Undo can be past the horizontal scroll edge at 1280px —
      // the bar scrolls by design — so use the always-visible pen tool.)
      const undo = document.querySelector('[data-tool="core.pen"]');
      const ub = undo.getBoundingClientRect();
      const top = document.elementFromPoint(ub.left + ub.width / 2, ub.top + ub.height / 2);
      return {
        dpr: devicePixelRatio,
        viewW: Math.round(view.width), wrapW: Math.round(wrap.width),
        viewBottom: Math.round(view.bottom), toolbarTop: Math.round(toolbar.top),
        undoHit: undo === top || undo.contains(top),
      };
    });
    check("hidpi (dpr=2): canvas CSS size fits its wrap (no toolbar overlap)",
      hidpi.dpr === 2 && hidpi.viewW <= hidpi.wrapW && hidpi.viewBottom <= hidpi.toolbarTop + 1,
      JSON.stringify(hidpi));
    check("hidpi (dpr=2): a toolbar button is the top element at its center (canvas not covering)",
      hidpi.undoHit, JSON.stringify(hidpi));

    // Same bug class, user-visible symptom: pre-fix, the dpr× canvas painted
    // ink at dpr× the pointer's distance from the view origin. Draw a stroke
    // at a known spot (before/after pixel diff isolates it) and require the
    // lead dab to land under the pointer.
    const hit = await hp.evaluate(() => {
      const canvas = document.getElementById("view");
      const ctx = canvas.getContext("2d");
      const before = ctx.getImageData(0, 0, canvas.width, canvas.height);
      const r = canvas.getBoundingClientRect();
      // stroke at canvas-local (400, 300) CSS px, 60px right
      const ev = (type, x, buttons) => new PointerEvent(type, {
        bubbles: true, pointerId: 7, pointerType: "mouse", isPrimary: true,
        pressure: buttons ? 0.5 : 0, buttons,
        clientX: r.left + x, clientY: r.top + 300,
      });
      canvas.dispatchEvent(ev("pointerdown", 400, 1));
      for (let x = 410; x <= 460; x += 10) canvas.dispatchEvent(ev("pointermove", x, 1));
      canvas.dispatchEvent(ev("pointerup", 460, 0));
      return new Promise((resolve) => setTimeout(() => {
        const after = ctx.getImageData(0, 0, canvas.width, canvas.height);
        const b = before.data, a = after.data;
        let n = 0, minX = 1e9, minY = 1e9, maxY = -1e9;
        for (let i = 0; i < a.length; i += 4) {
          if (Math.abs(a[i] - b[i]) + Math.abs(a[i + 1] - b[i + 1]) + Math.abs(a[i + 2] - b[i + 2]) > 30) {
            const p = i / 4, x = p % canvas.width, y = (p / canvas.width) | 0;
            n++; if (x < minX) minX = x; if (y < minY) minY = y; if (y > maxY) maxY = y;
          }
        }
        resolve({ dpr: devicePixelRatio, n, minX, minY, maxY });
      }, 300));
    });
    // lead dab is always stamped at the first sample: expect ink starting at
    // (400×dpr − brush radius) on the y=300 line, within a brush-width slack.
    const leadX = 400 * hit.dpr, leadY = 300 * hit.dpr;
    check("hidpi (dpr=2): stroke ink lands under the pointer (not dpr× displaced)",
      hit.n > 20 && Math.abs(hit.minX - leadX) <= 24 && Math.abs((hit.minY + hit.maxY) / 2 - leadY) <= 24,
      JSON.stringify({ ...hit, leadX, leadY }));
    await hidpiCtx.close();
  } finally {
    await browser.close();
  }

  if (failures.length) throw new Error(`${failures.length} check(s) failed: ${failures.join("; ")}`);
  console.log("Tablet-UI E2E: all checks passed");
}