import { chromium } from "playwright-core";
const browser = await chromium.launch({ executablePath: "/usr/bin/microsoft-edge", headless: true, args: ["--no-sandbox"] });
const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage();
await page.goto("http://localhost:5199/");
await page.waitForSelector("#shelf h1");
const probe = (tag) => page.evaluate((t) => {
  const acc = document.getElementById("tools-accordion");
  const btn = document.querySelector('[data-tool="core.pen"]');
  const side = document.getElementById("side");
  const list = document.getElementById("side-list");
  const r = btn?.getBoundingClientRect();
  return { t, accOpen: acc?.open ?? null, btnCount: document.querySelectorAll("[data-tool]").length,
    btnVisible: btn ? !!btn.offsetParent : null,
    btnRect: r ? [Math.round(r.left), Math.round(r.top)] : null,
    sideRect: side ? [side.clientHeight, side.scrollHeight] : null,
    listRect: list ? [list.clientHeight, list.scrollHeight] : null,
    mode: window.__gpen?.editor?.mode ?? null };
}, tag);
console.log(JSON.stringify(await probe("fresh")));
await page.click(".newbook");
await page.fill(".modal input[type=text]", "SD");
await page.click('[data-template="single"]');
await page.click("[data-create]");
await page.waitForSelector("#editor");
await page.waitForFunction(() => !!window.__gpen);
console.log(JSON.stringify(await probe("book")));
for (let i = 0; i < 2; i++) { await page.click("text=＋ Add page"); await page.waitForTimeout(250); }
console.log(JSON.stringify(await probe("3pages")));
await page.locator("[data-add-cell]").nth(2).click();
await page.click("[data-add-shape='rect']");
await page.waitForTimeout(250);
console.log(JSON.stringify(await probe("cell-added")));
await browser.close();
