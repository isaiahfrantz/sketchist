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
  } finally {
    await browser.close();
  }

  if (failures.length) throw new Error(`${failures.length} check(s) failed: ${failures.join("; ")}`);
  console.log("Tablet-UI E2E: all checks passed");
}