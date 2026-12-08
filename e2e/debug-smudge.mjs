import { chromium } from "playwright-core";
const browser = await chromium.launch({ executablePath: "/usr/bin/microsoft-edge", headless: true, args: ["--no-sandbox"] });
const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } });
const page = await ctx.newPage();
page.on("pageerror", (e) => console.log("PAGEERROR:", String(e).slice(0, 200)));
await page.goto("http://localhost:5199/");
await page.waitForSelector("#shelf h1");
await page.click(".newbook");
await page.fill(".modal input[type=text]", "SM");
await page.click('[data-template="single"]');
await page.click("[data-create]");
await page.waitForSelector("#editor");
await page.waitForFunction(() => !!window.__gpen);
await page.evaluate(() => window.__gpen.viewReset());
const stats = () => page.evaluate(() => {
  const c = document.getElementById("view");
  const img = c.getContext("2d").getImageData(0, 0, c.width, c.height).data;
  let n = 0, sx = 0;
  for (let i = 0; i < img.length; i += 4) {
    if (Math.abs(img[i] - 244) + Math.abs(img[i + 1] - 241) + Math.abs(img[i + 2] - 234) > 40) { n++; sx += (i / 4) % c.width; }
  }
  return { n, cx: n ? sx / n : 0, tool: window.__gpen.editor.surface.page.tool.id };
});
const drag = (x0, y0, x1, y1) => page.evaluate(([x0, y0, x1, y1]) => {
  const canvas = document.getElementById("view");
  const rect = canvas.getBoundingClientRect();
  const ev = (type, x, y, last) => new PointerEvent(type, {
    pointerId: 5, pointerType: "pen", isPrimary: true, button: 0,
    buttons: last ? 0 : 1, pressure: 0.6,
    clientX: rect.left + x, clientY: rect.top + y, bubbles: true, cancelable: true,
  });
  const n = 40;
  canvas.dispatchEvent(ev("pointerdown", x0, y0, false));
  for (let i = 1; i <= n; i++) canvas.dispatchEvent(ev("pointermove", x0 + ((x1 - x0) * i) / n, y0 + ((y1 - y0) * i) / n, i === n));
  canvas.dispatchEvent(ev("pointerup", x1, y1, true));
}, [x0, y0, x1, y1]);
const P = (px, py) => [20 + 0.35 * px, 20 + 0.35 * py];
await page.click('[data-tool="core.pen"]');
await drag(...P(600, 900), ...P(1000, 1300));
console.log("after pen:", JSON.stringify(await stats()));
await page.click('[data-tool="core.smudge"]');
console.log("tool now:", JSON.stringify(await stats()));
await drag(...P(700, 1000), ...P(1100, 1400));
console.log("after smudge:", JSON.stringify(await stats()));
await browser.close();
