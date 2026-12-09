import { chromium } from "playwright-core";
const browser = await chromium.launch({ executablePath: "/usr/bin/microsoft-edge", headless: true, args: ["--no-sandbox"] });
const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage();
await page.goto("http://localhost:5199/");
await page.waitForSelector("#shelf h1");
await page.click(".newbook");
await page.fill(".modal input[type=text]", "FL");
await page.click('[data-template="single"]');
await page.click("[data-create]");
await page.waitForSelector("#editor");
await page.waitForFunction(() => !!window.__gpen);
await page.evaluate(() => window.__gpen.viewReset());
const P = (px, py) => [20 + 0.35 * px, 20 + 0.35 * py];
const rect = await page.evaluate(() => { const r = document.getElementById("view").getBoundingClientRect(); return [r.left, r.top]; });
const MV = (px, py) => [rect[0] + P(px, py)[0], rect[1] + P(px, py)[1]];
const stroke = (a, b) => page.evaluate(([a, b]) => {
  const canvas = document.getElementById("view");
  const r = canvas.getBoundingClientRect();
  const ev = (type, x, y, last) => new PointerEvent(type, {
    pointerId: 7, pointerType: "pen", isPrimary: true, button: 0,
    buttons: last ? 0 : 1, pressure: last ? 0 : 0.6,
    clientX: r.left + x, clientY: r.top + y, bubbles: true, cancelable: true,
  });
  canvas.dispatchEvent(ev("pointerdown", a[0], a[1], false));
  for (let i = 1; i <= 40; i++) canvas.dispatchEvent(ev("pointermove", a[0] + ((b[0]-a[0])*i)/40, a[1] + ((b[1]-a[1])*i)/40, i === 40));
  canvas.dispatchEvent(ev("pointerup", b[0], b[1], true));
}, [a, b]);
const probe = (tag) => page.evaluate((t) => {
  const ed = window.__gpen.editor;
  const g = ed.surface.page.grid;
  const m = ed.selectionMask;
  let mn = 0; if (m) for (const v of m.data) mn += v;
  const c = document.getElementById("view");
  const img = c.getContext("2d").getImageData(0, 0, c.width, c.height).data;
  let ink = 0;
  for (let i = 0; i < img.length; i += 4) {
    if (img[i+3] > 0 && Math.abs(img[i]-244) + Math.abs(img[i+1]-241) + Math.abs(img[i+2]-234) > 40) ink++;
  }
  return { t, maskPx: mn, ink, at800: g.getPixel(800, 1100), bbox: m ? [m.ox, m.oy, m.w, m.h] : null };
}, tag);
await stroke(P(600, 900), P(1000, 1300));
console.log(JSON.stringify(await probe("drawn")));
await page.click('[data-tool="core.magic"]');
await page.mouse.click(...MV(800, 1100));
await page.waitForTimeout(100);
console.log(JSON.stringify(await probe("selected")));
await page.click('[data-selection-bar] button[title="Grow the selection"]');
await page.waitForTimeout(100);
console.log(JSON.stringify(await probe("grew")));
await page.click('[data-selection-bar] button[title="Flip horizontal"]');
await page.waitForTimeout(150);
console.log(JSON.stringify(await probe("flipped")));
// touch tap like m3 does
await page.evaluate(([x, y]) => {
  const canvas = document.getElementById("view");
  const r = canvas.getBoundingClientRect();
  const ev = (type) => new PointerEvent(type, {
    pointerId: 9, pointerType: "touch", isPrimary: true, button: 0,
    buttons: type === "pointerup" ? 0 : 1,
    clientX: r.left + x, clientY: r.top + y, bubbles: true, cancelable: true,
  });
  canvas.dispatchEvent(ev("pointerdown"));
  canvas.dispatchEvent(ev("pointerup"));
}, P(800, 1100));
await page.waitForTimeout(100);
console.log(JSON.stringify(await probe("tapped")));
await page.keyboard.press("Delete");
await page.waitForTimeout(200);
console.log(JSON.stringify(await probe("deleted")));
await browser.close();
