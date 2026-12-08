/**
 * M5 E2E — export (DESIGN §5.4): PNG page / CBZ book / PDF book. Exports go
 * through the app compositor (paintPage), so we verify the bytes themselves:
 * PNG magic + ink content, CBZ zip entries via Node-side unzip, PDF magic +
 * dpi size ordering, and the UI download flow.
 */
import { chromium } from "playwright-core";
import { existsSync, readFileSync, mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

const require = createRequire(fileURLToPath(new URL("../packages/engine/package.json", import.meta.url)));
const { unzipSync: unzip } = require("fflate");

const BROWSER_CANDIDATES = [
  process.env.GPEN_E2E_BROWSER,
  "/usr/bin/microsoft-edge",
  "/usr/bin/brave-browser",
  "/usr/bin/vivaldi-stable",
  "/usr/bin/google-chrome",
  "/usr/bin/chromium",
].filter(Boolean);

const failures = [];
function check(name, ok, detail = "") {
  if (ok) console.log(`  PASS  ${name}`);
  else { failures.push(name); console.log(`  FAIL  ${name}${detail ? ` — ${detail}` : ""}`); }
}

export async function runSpec({ url }) {
  failures.length = 0;
  const exe = BROWSER_CANDIDATES.find((b) => existsSync(b));
  if (!exe) throw new Error("no Chromium-family browser found (set GPEN_E2E_BROWSER)");
  console.log(`M5 E2E browser: ${exe}`);
  const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
  try {
    const context = await browser.newContext({ viewport: { width: 1280, height: 900 }, acceptDownloads: true });
    const page = await context.newPage();
    await page.goto(url);
    await page.waitForSelector("#shelf h1");

    const S = (px, py) => [20 + 0.35 * px, 20 + 0.35 * py];
    const stroke = (pts) => page.evaluate((pts) => {
      const canvas = document.getElementById("view");
      const rect = canvas.getBoundingClientRect();
      const ev = (type, i, last) => new PointerEvent(type, {
        pointerId: 7, pointerType: "pen", isPrimary: true, button: 0,
        buttons: last ? 0 : 1, pressure: last ? 0 : 0.6,
        clientX: rect.left + pts[i][0], clientY: rect.top + pts[i][1],
        bubbles: true, cancelable: true,
      });
      canvas.dispatchEvent(ev("pointerdown", 0, false));
      for (let i = 1; i < pts.length; i++) canvas.dispatchEvent(ev("pointermove", i, false));
      canvas.dispatchEvent(ev("pointerup", pts.length - 1, true));
    }, pts);
    const line = (a, b, step = 8) => {
      const n = Math.max(2, Math.ceil(Math.hypot(b[0] - a[0], b[1] - a[1]) / step));
      return Array.from({ length: n + 1 }, (_, i) => [a[0] + ((b[0] - a[0]) * i) / n, a[1] + ((b[1] - a[1]) * i) / n]);
    };

    // ---------- setup: book with ink on page 1, plus a second page ----------
    await page.click(".newbook");
    await page.fill(".modal input[type=text]", "E2E Export");
    await page.click('[data-template="single"]');
    await page.click("[data-create]");
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.evaluate(() => window.__gpen.viewReset());
    await stroke(line(S(300, 300), S(400, 360)));
    await page.evaluate(() => window.__gpen.drawFrame());
    // a balloon too — exports must include lettering
    await page.click("[data-letter-mode]");
    await page.click("[data-add-balloon]");
    // second page (duplicate keeps cells)
    const clickButton = (text) => page.evaluate((t) => {
      const b = [...document.querySelectorAll("button")].find((x) => x.textContent.includes(t));
      if (!b) throw new Error(`button not found: ${t}`);
      b.click();
    }, text);
    await clickButton("Duplicate");
    await page.waitForTimeout(300);
    await page.evaluate(() => window.__gpen.editor.saveAll());
    await page.waitForTimeout(300);

    // ---------- 1. PNG page export ----------
    const png = await page.evaluate(async () => {
      // page 1 explicitly — the active page is the duplicated page 2 (no stroke)
      const page1 = window.__gpen.editor.book.pageOrder[0];
      const bytes = await window.__gpen.exportPagePngBytes(page1);
      const bmp = await createImageBitmap(new Blob([bytes.slice()], { type: "image/png" }));
      const c = new OffscreenCanvas(bmp.width, bmp.height);
      const ctx = c.getContext("2d");
      ctx.drawImage(bmp, 0, 0);
      const img = ctx.getImageData(250, 250, 200, 150).data;
      let ink = 0;
      for (let i = 0; i < img.length; i += 4)
        if (Math.abs(img[i] - 244) + Math.abs(img[i + 1] - 241) + Math.abs(img[i + 2] - 234) > 40) ink++;
      return { len: bytes.length, magic: [bytes[0], bytes[1], bytes[2], bytes[3]], ink, w: bmp.width, h: bmp.height };
    });
    check("PNG export: magic + size", png.magic.join(",") === "137,80,78,71" && png.w === 1600 && png.h === 2200 && png.len > 500, JSON.stringify(png));
    check("PNG export contains the stroke ink", png.ink > 50, `ink=${png.ink}`);

    // ---------- 2. CBZ book export ----------
    const cbzB64 = await page.evaluate(async () => {
      const bytes = await window.__gpen.exportBookCbzBytes();
      let s = "";
      const chunk = 0x8000;
      for (let i = 0; i < bytes.length; i += chunk)
        s += String.fromCharCode(...bytes.subarray(i, i + chunk));
      return btoa(s);
    });
    const cbzFiles = unzip(Buffer.from(cbzB64, "base64"));
    const names = Object.keys(cbzFiles).sort();
    check("CBZ export: one entry per page, ordered names",
      names.length === 2 && names[0] === "page-001.png" && names[1] === "page-002.png", JSON.stringify(names));
    const isPng = (u8) => u8[0] === 137 && u8[1] === 80 && u8[2] === 78 && u8[3] === 71;
    check("CBZ entries are PNGs; inked page larger than blank",
      isPng(cbzFiles[names[0]]) && isPng(cbzFiles[names[1]]) && cbzFiles[names[0]].length > cbzFiles[names[1]].length,
      `p1=${cbzFiles[names[0]].length} p2=${cbzFiles[names[1]].length}`);

    // ---------- 3. PDF book export ----------
    const pdf150 = await page.evaluate(async () => {
      const bytes = await window.__gpen.exportBookPdfBytes(150);
      return { len: bytes.length, magic: String.fromCharCode(bytes[0], bytes[1], bytes[2], bytes[3]) };
    });
    const pdf72 = await page.evaluate(async () => {
      const bytes = await window.__gpen.exportBookPdfBytes(72);
      return { len: bytes.length };
    });
    check("PDF export: %PDF magic, both pages embedded", pdf150.magic === "%PDF" && pdf150.len > 10000, JSON.stringify(pdf150));
    check("PDF dpi ordering: 150dpi bigger than 72dpi", pdf150.len > pdf72.len, `${pdf150.len} vs ${pdf72.len}`);

    // ---------- 3b. webtoon vertical strip export (§6.15) ----------
    const webtoon = await page.evaluate(async () => {
      const bytes = await window.__gpen.exportBookWebtoonBytes();
      const bmp = await createImageBitmap(new Blob([bytes.slice()], { type: "image/png" }));
      return { magic: [bytes[0], bytes[1], bytes[2], bytes[3]], w: bmp.width, h: bmp.height };
    });
    const expectedH = Math.round(2200 * (1080 / 1600)) * 2; // 2 pages stacked at 1080 wide
    check("webtoon strip: PNG, 1080 wide, pages stacked",
      webtoon.magic.join(",") === "137,80,78,71" && webtoon.w === 1080 && webtoon.h === expectedH,
      JSON.stringify({ ...webtoon, expectedH }));

    // ---------- 4. UI export flow (CBZ download) ----------
    await page.click("[data-export]");
    await page.waitForSelector("[data-export-cbz]");
    check("webtoon export button present in dialog",
      (await page.locator("[data-export-webtoon]").count()) === 1);
    const [download] = await Promise.all([
      page.waitForEvent("download", { timeout: 30000 }),
      page.click("[data-export-cbz]"),
    ]);
    check("UI download: suggested filename", /e2e-export\.cbz$/i.test(download.suggestedFilename()), download.suggestedFilename());
    const dir = mkdtempSync(path.join(tmpdir(), "gpen-e2e5-"));
    const saved = path.join(dir, "book.cbz");
    await download.saveAs(saved);
    const uiFiles = unzip(new Uint8Array(readFileSync(saved)));
    check("UI-downloaded CBZ is a valid 2-page archive", Object.keys(uiFiles).length === 2, JSON.stringify(Object.keys(uiFiles)));
    // ---------- 5. export feedback: progress + re-entry guard (§6.35) ----------
    // 2 pages at 300 dpi is slow enough to observe the busy state
    await page.selectOption("[data-export-dpi]", "300");
    const downloads = [];
    page.on("download", (d) => downloads.push(d));
    // impatient double-click in ONE task (before React re-renders): the
    // synchronous ref guard must swallow the second click
    await page.evaluate(() => {
      const b = document.querySelector("[data-export-pdf]");
      b.click(); b.click();
    });
    await page.waitForSelector("[data-export-progress]", { timeout: 5000 });
    check("PDF export shows in-dialog progress", true);
    const busy = await page.evaluate(() => ({
      disabled: document.querySelector("[data-export-pdf]")?.disabled === true,
      exporting: document.querySelector("[data-exporting]")?.getAttribute("data-exporting") === "1",
    }));
    check("export buttons disable while exporting", busy.disabled && busy.exporting, JSON.stringify(busy));
    await page.waitForFunction(() =>
      document.querySelector("[data-export-pdf]")?.disabled === false, { timeout: 60000 });
    check("buttons re-enable after the export finishes", true);
    await page.waitForTimeout(500);
    check("repeated clicks produce exactly one download", downloads.length === 1, `n=${downloads.length}`);
    await page.keyboard.press("Escape");
  } finally {
    await browser.close();
  }

  if (failures.length) throw new Error(`${failures.length} check(s) failed: ${failures.join("; ")}`);
  console.log("M5 E2E: all checks passed");
}
