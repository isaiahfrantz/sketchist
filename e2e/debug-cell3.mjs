import { chromium } from "playwright-core";
const browser = await chromium.launch({ executablePath: "/usr/bin/microsoft-edge", headless: true, args: ["--no-sandbox"] });
const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage();
page.on("pageerror", (e) => console.log("PAGEERROR:", String(e).slice(0, 200)));
await page.goto("http://localhost:5199/");
await page.waitForSelector("#shelf h1");
await page.click(".newbook");
await page.fill(".modal input[type=text]", "P3");
await page.click('[data-template="single"]');
await page.click("[data-create]");
await page.waitForSelector("#editor");
await page.waitForFunction(() => !!window.__gpen);
await page.evaluate(() => window.__gpen.viewReset());
for (let i = 0; i < 2; i++) { await page.click("text=＋ Add page"); await page.waitForTimeout(250); }
await page.evaluate(() => window.__gpen.viewReset());
// wand active in draw mode (the user's state after testing magic select)
await page.click('[data-tool="core.magic"]');
const tool1 = await page.evaluate(() => window.__gpen.editor.surface.page.tool.id);
// add a cell on page 3 (third ＋ row)
await page.locator("[data-add-cell]").nth(2).click();
await page.click("[data-add-shape='rect']");
await page.waitForTimeout(200);
const after = await page.evaluate(() => ({
  mode: window.__gpen.editor.mode,
  selected: window.__gpen.editor.selectedCellId,
  cells: window.__gpen.editor.cellsOf(window.__gpen.editor.activePageId).length,
  tool: window.__gpen.editor.surface.page.tool.id,
}));
console.log("after create:", JSON.stringify(after), "(wand was", tool1 + ")");
// drag the new cell with a pen-type pointer — the wand must not swallow it
const P = (px, py) => [20 + 0.35 * px, 20 + 0.35 * py];
const drag = (from, to) => page.evaluate(([f, t]) => {
  const canvas = document.getElementById("view");
  const r = canvas.getBoundingClientRect();
  const ev = (type, x, y, last) => new PointerEvent(type, {
    pointerId: 7, pointerType: "pen", isPrimary: true, button: 0,
    buttons: last ? 0 : 1, pressure: last ? 0 : 0.6,
    clientX: r.left + x, clientY: r.top + y, bubbles: true, cancelable: true,
  });
  canvas.dispatchEvent(ev("pointerdown", f[0], f[1], false));
  for (let i = 1; i <= 6; i++) canvas.dispatchEvent(ev("pointermove", f[0] + ((t[0]-f[0])*i)/6, f[1] + ((t[1]-f[1])*i)/6, i === 6));
  canvas.dispatchEvent(ev("pointerup", t[0], t[1], true));
}, [from, to]);
const cellCenter = await page.evaluate(() => {
  const c = window.__gpen.editor.cellsOf(window.__gpen.editor.activePageId)[0];
  const pts = c.shape.points;
  return [(pts[0].x + pts[1].x) / 2, (pts[0].y + pts[1].y) / 2];
});
console.log("cell center:", JSON.stringify(cellCenter));
await drag(P(cellCenter[0], cellCenter[1]), P(cellCenter[0] + 80, cellCenter[1] + 80));
await page.waitForTimeout(200);
const afterDrag = await page.evaluate(() => {
  const c = window.__gpen.editor.cellsOf(window.__gpen.editor.activePageId)[0];
  const pts = c.shape.points;
  return [(pts[0].x + pts[1].x) / 2, (pts[0].y + pts[1].y) / 2];
});
console.log("cell center after drag:", JSON.stringify(afterDrag),
  "moved:", Math.abs(afterDrag[0] - cellCenter[0]) > 40);
// and the wand still selects ink in draw mode
await page.click("text=✏️ Draw");
await page.click('[data-tool="core.magic"]');
await page.mouse.click(...(await page.evaluate(([x, y]) => { const r = document.getElementById("view").getBoundingClientRect(); return [r.left + x, r.top + y]; }, P(cellCenter[0], cellCenter[1]))));
await page.waitForTimeout(150);
const msg = await page.textContent("#msg");
console.log("draw-mode wand msg:", msg);
await browser.close();
