/**
 * Debug stamp flow: create a stamp via the editor UI, select it, check the
 * page's stampMask and the ink shape. Usage: node e2e/debug-stamp.mjs [url]
 */
import { chromium } from "playwright-core";
import { existsSync } from "node:fs";

const url = process.argv[2] ?? "http://localhost:5199/";
const exe = [
  process.env.GPEN_E2E_BROWSER,
  "/usr/bin/microsoft-edge", "/usr/bin/brave-browser", "/usr/bin/vivaldi-stable",
  "/usr/bin/google-chrome", "/usr/bin/chromium",
].filter(Boolean).find((b) => existsSync(b));

const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
try {
  const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage();
  page.on("pageerror", (e) => console.log("PAGE-ERR:", String(e).slice(0, 300)));
  await page.goto(url);
  await page.waitForSelector("#shelf h1");
  await page.click(".newbook");
  await page.fill(".modal input[type=text]", "Stamp debug");
  await page.click('[data-template="blank"]');
  await page.click("[data-create]");
  await page.waitForSelector("#editor");
  await page.waitForFunction(() => !!window.__gpen);

  // 1. pick the Stamp tool
  await page.click('[data-tool="core.stamp"]');
  console.log("stamp picker visible:", await page.locator("[data-stamp-picker]").count());

  // 2. open the stamp editor, draw a big X-ish shape, save
  await page.click("[data-new-stamp]");
  await page.waitForSelector('[aria-label="New stamp"]');
  const box = await (await page.$('[aria-label="New stamp"] canvas')).boundingBox();
  // draw a thick horizontal bar (very different aspect from a dot)
  await page.mouse.move(box.x + 20, box.y + 80);
  await page.mouse.down();
  for (let x = 30; x <= 140; x += 10) await page.mouse.move(box.x + x, box.y + 80);
  await page.mouse.up();
  await page.fill('[aria-label="Stamp name"]', "Bar");
  await page.click("[data-save-stamp]");
  await page.waitForSelector('[aria-label="New stamp"]', { state: "detached" });
  console.log("stamp saved");

  // 3. inspect state: is the picker option there, is it selected, is the mask set?
  const state = await page.evaluate(() => {
    const sel = document.querySelector("[data-stamp-picker]");
    const ed = window.__gpen.editor;
    return {
      options: sel ? [...sel.options].map((o) => ({ v: o.value, t: o.textContent })) : null,
      value: sel?.value ?? null,
      stampMask: ed.surface.page.stampMask
        ? { w: ed.surface.page.stampMask.width, h: ed.surface.page.stampMask.height }
        : null,
    };
  });
  console.log("state after save:", JSON.stringify(state));

  // 4. explicitly select the stamp in the picker (as the user did)
  const opt = state.options?.find((o) => o.t === "Bar");
  if (opt) {
    await page.selectOption("[data-stamp-picker]", opt.v);
    const after = await page.evaluate(() => {
      const m = window.__gpen.editor.surface.page.stampMask;
      return m ? { w: m.width, h: m.height } : null;
    });
    console.log("stampMask after picker selection:", JSON.stringify(after));
  }

  // 5. draw a stroke; measure ink via pixel DIFF (only the stroke changes)
  const geo = await page.evaluate(() => {
    const r = document.getElementById("view").getBoundingClientRect();
    return [r.left, r.top];
  });
  await page.evaluate(() => {
    const c = document.getElementById("view");
    window.__before = c.getContext("2d").getImageData(0, 0, c.width, c.height);
  });
  await page.mouse.move(geo[0] + 300, geo[1] + 300);
  await page.mouse.down();
  for (let x = 310; x <= 430; x += 10) await page.mouse.move(geo[0] + x, geo[1] + 300);
  await page.mouse.up();
  await page.waitForTimeout(400);
  const ink = await page.evaluate(() => {
    const c = document.getElementById("view");
    const a = c.getContext("2d").getImageData(0, 0, c.width, c.height).data;
    const b = window.__before.data;
    let n = 0, x0 = 1e9, y0 = 1e9, x1 = -1, y1 = -1;
    for (let i = 0; i < a.length; i += 4) {
      if (Math.abs(a[i] - b[i]) + Math.abs(a[i + 1] - b[i + 1]) + Math.abs(a[i + 2] - b[i + 2]) > 30) {
        const p = i / 4, x = p % c.width, y = (p / c.width) | 0;
        n++; if (x < x0) x0 = x; if (x > x1) x1 = x; if (y < y0) y0 = y; if (y > y1) y1 = y;
      }
    }
    return { n, w: x1 - x0, h: y1 - y0 };
  });
  console.log("stroke ink bbox (backing px):", JSON.stringify(ink));
  console.log(ink.h > ink.w * 3 ? "RESULT: DOTS (bug present)" : "RESULT: STAMPED BAR (fixed)");
  await page.screenshot({ path: "/tmp/gpen-stamp-debug.png" });
} finally {
  await browser.close();
}