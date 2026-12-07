/**
 * Headed smoke test: open the built app in a REAL window (Wayland/X11 desktop),
 * create a book, draw with real mouse input, verify OPFS restore across a
 * reload, and save a screenshot as device-matrix evidence.
 *
 *   node scripts/smoke-headed.mjs [browserExe]
 */
import { chromium } from "playwright-core";
import { createRequire } from "node:module";
import { mkdirSync, existsSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const require = createRequire(fileURLToPath(new URL("../apps/desktop/package.json", import.meta.url)));
const { startStaticServer } = require("./dist/server.js");
const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const exe = process.argv[2] ?? "/usr/bin/microsoft-edge";
if (!existsSync(exe)) { console.error("no browser at", exe); process.exit(1); }

const server = await startStaticServer(path.join(repo, "apps/web/dist"));
console.log("app served at", server.url);
const browser = await chromium.launch({ executablePath: exe, headless: false, args: ["--no-sandbox"] });
try {
  const page = await browser.newPage({ viewport: { width: 1280, height: 900 } });
  await page.goto(server.url);
  await page.waitForSelector("#shelf h1");
  console.log("bookshelf rendered in a headed window");

  // create a book
  await page.click(".newbook");
  await page.fill(".modal input[type=text]", "Headed Smoke");
  await page.click('[data-template="single"]');
  await page.click("[data-create]");
  await page.waitForSelector("#editor");
  await page.waitForFunction(() => !!window.__gpen);

  // draw with REAL mouse input (CDP -> real pointer events in the window)
  const canvas = await page.locator("#view").boundingBox();
  const cx = canvas.x + 300, cy = canvas.y + 250;
  await page.mouse.move(cx, cy);
  await page.mouse.down();
  for (let i = 1; i <= 12; i++) await page.mouse.move(cx + i * 18, cy + i * 9, { steps: 2 });
  await page.mouse.up();
  await page.evaluate(() => window.__gpen.drawFrame());
  const ink = await page.evaluate(() => {
    const c = document.getElementById("view");
    const img = c.getContext("2d").getImageData(0, 0, c.width, c.height).data;
    let n = 0;
    for (let i = 0; i < img.length; i += 4)
      if (Math.abs(img[i] - 244) + Math.abs(img[i + 1] - 241) + Math.abs(img[i + 2] - 234) > 40) n++;
    return n;
  });
  console.log("headed draw ink pixels:", ink);

  // OPFS restore across reload (real window, real storage)
  await page.evaluate(() => window.__gpen.editor.saveAll());
  await page.waitForTimeout(300);
  await page.reload();
  await page.waitForSelector("#editor");
  await page.waitForFunction(() => !!window.__gpen);
  await page.evaluate(() => { window.__gpen.drawFrame(); window.__gpen.drawFrame(); });
  const inkAfter = await page.evaluate(() => {
    const c = document.getElementById("view");
    const img = c.getContext("2d").getImageData(0, 0, c.width, c.height).data;
    let n = 0;
    for (let i = 0; i < img.length; i += 4)
      if (Math.abs(img[i] - 244) + Math.abs(img[i + 1] - 241) + Math.abs(img[i + 2] - 234) > 40) n++;
    return n;
  });
  console.log("ink after reload (OPFS restore):", inkAfter);

  const dir = path.join(repo, "docs/testing/screenshots");
  mkdirSync(dir, { recursive: true });
  const shot = path.join(dir, `linux-headed-${new Date().toISOString().slice(0, 10)}.png`);
  await page.screenshot({ path: shot });
  console.log("screenshot:", path.relative(repo, shot));
  console.log(ink > 50 && inkAfter > 50 ? "HEADED SMOKE OK" : "HEADED SMOKE FAILED");
  process.exitCode = ink > 50 && inkAfter > 50 ? 0 : 1;
} finally {
  await browser.close();
  await server.close();
}
