import { chromium } from "playwright-core";
const browser = await chromium.launch({ executablePath: "/usr/bin/microsoft-edge", headless: true, args: ["--no-sandbox"] });
const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } });
const page = await ctx.newPage();
page.on("pageerror", (e) => console.log("PAGEERROR:", String(e).slice(0, 300)));
page.on("console", (m) => { if (m.type() === "error") console.log("CONSOLE:", m.text().slice(0, 300)); });
await page.goto("http://localhost:5199/");
await page.waitForSelector("#shelf h1");
await page.click(".newbook");
await page.fill(".modal input[type=text]", "LP");
await page.click('[data-template="single"]');
await page.click("[data-create]");
await page.waitForSelector("#editor");
await page.waitForFunction(() => !!window.__gpen);
await page.evaluate(() => {
  const b = document.querySelector('[data-tool="core.eraser"]');
  const r = b.getBoundingClientRect();
  b.dispatchEvent(new PointerEvent("pointerdown", {
    pointerId: 21, pointerType: "touch", isPrimary: true, button: 0, buttons: 1,
    clientX: r.left + r.width / 2, clientY: r.top + r.height / 2, bubbles: true, cancelable: true,
  }));
});
await page.waitForTimeout(900);
const state = await page.evaluate(() => ({
  popup: !!document.querySelector("[data-tool-settings-popup]"),
  backs: document.querySelectorAll(".modal-back").length,
}));
console.log("STATE:", JSON.stringify(state));
await browser.close();
