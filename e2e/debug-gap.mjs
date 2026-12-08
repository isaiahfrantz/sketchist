import { chromium } from "playwright-core";
const browser = await chromium.launch({ executablePath: "/usr/bin/microsoft-edge", headless: true, args: ["--no-sandbox"] });
const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } });
const page = await ctx.newPage();
page.on("pageerror", (e) => console.log("PAGEERROR:", String(e).slice(0, 400)));
await page.goto("http://localhost:5199/").catch(() => {});
await page.waitForSelector("#shelf h1", { timeout: 15000 });
await page.click(".newbook");
await page.fill(".modal input[type=text]", "Gap");
await page.click('[data-template="single"]');
await page.click("[data-create]");
await page.waitForSelector("#editor");
await page.waitForFunction(() => !!window.__gpen);
await page.evaluate(() => window.__gpen.viewReset());
const base = await page.evaluate(() => {
  const canvas = document.getElementById("view");
  const ctx = canvas.getContext("2d");
  let dark = 0;
  const img = ctx.getImageData(0, 0, canvas.width, canvas.height).data;
  for (let i = 0; i < img.length; i += 4) {
    if (Math.abs(img[i] - 244) + Math.abs(img[i + 1] - 241) + Math.abs(img[i + 2] - 234) > 40) dark++;
  }
  return { dark, w: canvas.width, h: canvas.height, cells: window.__gpen.editor.cellsOf(window.__gpen.editor.activePageId).length };
});
console.log("BASELINE:", JSON.stringify(base));
await page.evaluate(() => {
  const ed = window.__gpen.editor;
  const pid = ed.activePageId;
  const mk = (id, x, y, w, h) => ({
    id,
    shape: { kind: "rect", points: [{ x, y }, { x: x + w, y: y + h }] },
    border: { style: "solid", width: 4, color: { r: 57, g: 65, b: 78 }, nibAngle: Math.PI / 4 },
    transform: { x: 0, y: 0, scale: 1, rotation: 0 },
    clipOverlying: true, canvasDocId: id + "-canvas",
  });
  ed.setCells(pid, [mk("cell-back", 400, 500, 800, 600), mk("cell-front", 700, 700, 800, 600)]);
  ed.selectedCellId = null;
  ed.book.meta.cellGap = 8;
});
await page.waitForTimeout(600);
const col = await page.evaluate(() => {
  const canvas = document.getElementById("view");
  const ctx = canvas.getContext("2d");
  const out = [];
  for (let x = 255; x <= 270; x++) {
    const d = ctx.getImageData(x, 300, 1, 1).data;
    out.push(`${x}:${d[0]},${d[1]},${d[2]}`);
  }
  return out.join(" ");
});
console.log("column@y300:", col);
await page.screenshot({ path: "/tmp/gap-debug.png" });
await browser.close();
