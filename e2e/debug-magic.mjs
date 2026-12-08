import { chromium } from "playwright-core";
const browser = await chromium.launch({ executablePath: "/usr/bin/microsoft-edge", headless: true, args: ["--no-sandbox"] });
const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } });
const page = await ctx.newPage();
page.on("pageerror", (e) => console.log("PAGEERROR:", String(e).slice(0, 300)));
await page.goto("http://localhost:5199/");
await page.waitForSelector("#shelf h1");
await page.click(".newbook");
await page.fill(".modal input[type=text]", "MG");
await page.click('[data-template="single"]');
await page.click("[data-create]");
await page.waitForSelector("#editor");
await page.waitForFunction(() => !!window.__gpen);
const P = (px, py) => [20 + 0.35 * px, 20 + 0.35 * py];
await page.evaluate(([a, b]) => {
  const canvas = document.getElementById("view");
  const rect = canvas.getBoundingClientRect();
  const ev = (type, x, y, last) => new PointerEvent(type, {
    pointerId: 5, pointerType: "pen", isPrimary: true, button: 0,
    buttons: last ? 0 : 1, pressure: last ? 0 : 0.6,
    clientX: rect.left + x, clientY: rect.top + y, bubbles: true, cancelable: true,
  });
  canvas.dispatchEvent(ev("pointerdown", a[0], a[1], false));
  for (let i = 1; i <= 30; i++) canvas.dispatchEvent(ev("pointermove", a[0] + ((b[0] - a[0]) * i) / 30, a[1] + ((b[1] - a[1]) * i) / 30, i === 30));
  canvas.dispatchEvent(ev("pointerup", b[0], b[1], true));
}, [P(600, 900), P(1000, 1300)]);
await page.click('[data-tool="core.magic"]');
const toolApplied = await page.evaluate(() => window.__gpen.editor.surface.page.tool.id);
console.log("applied tool:", toolApplied);
await page.mouse.click(P(800, 1100)[0], P(800, 1100)[1]);
await page.waitForTimeout(400);
const state = await page.evaluate(() => ({ shape: !!window.__gpen.editor.selectionShape }));
console.log("after magic click:", JSON.stringify(state));
await page.screenshot({ path: "/tmp/magic-select.png" });
await browser.close();
