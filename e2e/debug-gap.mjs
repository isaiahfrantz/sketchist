import { chromium } from "playwright-core";
const browser = await chromium.launch({ executablePath: "/usr/bin/microsoft-edge", headless: true, args: ["--no-sandbox"] });
const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage();
await page.goto("http://localhost:5199/");
await page.waitForSelector("#shelf h1");
await page.click(".newbook");
await page.fill(".modal input[type=text]", "GP");
await page.click('[data-template="single"]');
await page.click("[data-create]");
await page.waitForSelector("#editor");
await page.waitForFunction(() => !!window.__gpen);
await page.evaluate(() => window.__gpen.viewReset());
await page.evaluate(() => {
  const ed = window.__gpen.editor;
  const mk = (id, x, y, w, h) => ({
    id, shape: { kind: "rect", points: [{ x, y }, { x: x + w, y: y + h }] },
    border: { style: "solid", width: 4, color: { r: 57, g: 65, b: 78 }, nibAngle: Math.PI / 4 },
    transform: { x: 0, y: 0, scale: 1, rotation: 0 },
    clipOverlying: true, canvasDocId: id + "-canvas",
  });
  ed.setCells(ed.activePageId, [mk("cell-back", 400, 500, 800, 600), mk("cell-front", 700, 700, 800, 600)]);
  ed.cellGap = 8;
});
await page.waitForTimeout(400);
const row = await page.evaluate(() => {
  const c = document.getElementById("view");
  const dpr = window.devicePixelRatio || 1;
  const ctx = c.getContext("2d");
  const y = Math.round((20 + 0.35 * 1000) * dpr);
  const out = [];
  for (let x = 250; x <= 272; x++) {
    const d = ctx.getImageData(x, y, 1, 1).data;
    out.push([x, d[0], d[1], d[2]]);
  }
  return out;
});
for (const [x, r, g, b] of row) console.log(x, r, g, b);
await browser.close();
