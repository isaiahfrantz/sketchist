import { chromium } from "playwright-core";
const browser = await chromium.launch({ executablePath: "/usr/bin/microsoft-edge", headless: true, args: ["--no-sandbox"] });
const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage();
page.on("pageerror", (e) => console.log("PAGEERROR:", String(e).slice(0, 200)));
await page.goto("http://localhost:5199/");
await page.waitForSelector("#shelf h1");
await page.click(".newbook");
await page.fill(".modal input[type=text]", "BL");
await page.click('[data-template="single"]');
await page.click("[data-create]");
await page.waitForSelector("#editor");
await page.waitForFunction(() => !!window.__gpen);
await page.evaluate(() => window.__gpen.viewReset());
// letter mode + add a balloon
await page.click("[data-letter-mode]");
await page.click("[data-add-balloon]");
await page.waitForTimeout(200);
const b0 = await page.evaluate(() => {
  const ed = window.__gpen.editor;
  const o = ed.objectsOf(ed.activePageId)[0];
  return { x: o.x, y: o.y, w: o.w, h: o.h, sel: ed.selectedObjectId === o.id };
});
console.log("balloon:", JSON.stringify(b0));
const P = (px, py) => [20 + 0.35 * px, 20 + 0.35 * py];
const rect = await page.evaluate(() => { const r = document.getElementById("view").getBoundingClientRect(); return [r.left, r.top]; });
const drag = (from, to) => page.evaluate(([f, t]) => {
  const canvas = document.getElementById("view");
  const r = canvas.getBoundingClientRect();
  const ev = (type, x, y, last) => new PointerEvent(type, {
    pointerId: 21, pointerType: "mouse", isPrimary: true, button: 0,
    buttons: last ? 0 : 1,
    clientX: r.left + x, clientY: r.top + y, bubbles: true, cancelable: true,
  });
  canvas.dispatchEvent(ev("pointerdown", f[0], f[1], false));
  for (let i = 1; i <= 5; i++) canvas.dispatchEvent(ev("pointermove", f[0] + ((t[0]-f[0])*i)/5, f[1] + ((t[1]-f[1])*i)/5, i === 5));
  canvas.dispatchEvent(ev("pointerup", t[0], t[1], true));
}, [from, to]);
// drag the body
await drag(P(b0.x + b0.w / 2, b0.y + b0.h / 2), P(b0.x + b0.w / 2 + 100, b0.y + b0.h / 2 + 100));
await page.waitForTimeout(150);
const b1 = await page.evaluate(() => {
  const o = window.__gpen.editor.objectsOf(window.__gpen.editor.activePageId)[0];
  return { x: o.x, y: o.y, w: o.w, h: o.h };
});
console.log("after body drag:", JSON.stringify(b1), "moved:", Math.abs(b1.x - b0.x - 100) < 2);
// corner resize: grab the bottom-right corner handle
await drag(P(b1.x + b1.w, b1.y + b1.h), P(b1.x + b1.w + 100, b1.y + b1.h + 60));
await page.waitForTimeout(150);
const b2 = await page.evaluate(() => {
  const o = window.__gpen.editor.objectsOf(window.__gpen.editor.activePageId)[0];
  return { x: o.x, y: o.y, w: o.w, h: o.h };
});
console.log("after corner drag:", JSON.stringify(b2));
await page.screenshot({ path: "/tmp/balloon.png" });
// two overlapping cells: current gap-line rendering
await page.evaluate(() => {
  const ed = window.__gpen.editor;
  ed.mode = "cells";
  const mk = (id, x0, y0, x1, y1) => ({
    id, canvasDocId: id + "-c",
    shape: { kind: "rect", points: [{ x: x0, y: y0 }, { x: x1, y: y1 }] },
    border: { style: "solid", width: 6, color: { r: 16, g: 16, b: 20 } },
    transform: { x: 0, y: 0, scale: 1, rotation: 0 },
    clipOverlying: true,
  });
  ed.setCells(ed.activePageId, [mk("ga", 200, 300, 900, 1100), mk("gb", 700, 700, 1400, 1500)]);
  ed.selectedObjectId = null;
});
await page.waitForTimeout(300);
await page.screenshot({ path: "/tmp/gap10.png" });
await page.evaluate(() => { window.__gpen.editor.cellGap = 0; });
await page.waitForTimeout(300);
await page.screenshot({ path: "/tmp/gap0.png" });
console.log("done");
await browser.close();
