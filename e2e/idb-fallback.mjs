/**
 * Persistence-fallback E2E (DESIGN §5.1 backend 1): a non-secure-context
 * origin (plain http on a LAN IP — the tablet-testing case) exposes no
 * `navigator.storage`, so OPFS cannot win; the app must fall back to
 * IndexedDB and keep persisting across reloads. The control context
 * (localhost = secure context) must still get OPFS.
 */
import { chromium } from "playwright-core";
import { existsSync } from "node:fs";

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
  console.log(`IDB-fallback E2E browser: ${exe}`);
  const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
  try {
    // ---------- 1. control: localhost is a secure context → OPFS ----------
    const ctxA = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const pageA = await ctxA.newPage();
    await pageA.goto(url);
    await pageA.waitForSelector("#shelf h1");
    const idA = await pageA.evaluate(() => window.__gpenStoreInfo?.id);
    check("control origin gets OPFS", idA === "opfs", String(idA));
    await ctxA.close();

    // ---------- 2. kill navigator.storage → IndexedDB fallback ----------
    const ctxB = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    await ctxB.addInitScript(() => {
      Object.defineProperty(navigator, "storage", { get: () => undefined, configurable: true });
    });
    const page = await ctxB.newPage();
    await page.goto(url);
    await page.waitForSelector("#shelf h1");
    const idB = await page.evaluate(() => window.__gpenStoreInfo?.id);
    check("no-OPFS origin falls back to IndexedDB", idB === "idb", String(idB));

    // ---------- 3. book + stroke persist across reload on the fallback ----------
    await page.click(".newbook");
    await page.fill(".modal input[type=text]", "IDB Book");
    await page.click('[data-template="single"]');
    await page.click("[data-create]");
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.evaluate(() => window.__gpen.viewReset());

    const S = (px, py) => [20 + 0.35 * px, 20 + 0.35 * py]; // page -> canvas-local at viewReset
    const line = (a, b, step = 8) => {
      const n = Math.max(2, Math.ceil(Math.hypot(b[0] - a[0], b[1] - a[1]) / step));
      return Array.from({ length: n + 1 }, (_, i) => [a[0] + ((b[0] - a[0]) * i) / n, a[1] + ((b[1] - a[1]) * i) / n]);
    };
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
    const ink = () => page.evaluate(() => {
      const canvas = document.getElementById("view");
      const dpr = window.devicePixelRatio || 1;
      const ctx = canvas.getContext("2d");
      const img = ctx.getImageData(0, 0, canvas.width, canvas.height).data;
      let n = 0;
      for (let i = 0; i < img.length; i += 4) {
        // paper is #f4f1ea (244,241,234); anything clearly different is ink
        if (Math.abs(img[i] - 244) + Math.abs(img[i + 1] - 241) + Math.abs(img[i + 2] - 234) > 40) n++;
      }
      return n;
    });

    stroke(line(S(200, 300), S(600, 700)));
    const inkBefore = await ink();
    check("stroke draws on the fallback store", inkBefore > 50, `got ${inkBefore}`);
    await page.evaluate(() => window.__gpen.saveNow());

    // reload: the hash route (#/b/<id>) restores the editor directly
    await page.reload();
    await page.waitForFunction(
      () => !!document.getElementById("editor") || !!document.querySelector("#shelf h1"),
      { timeout: 15000 },
    );
    const idAfter = await page.evaluate(() => window.__gpenStoreInfo?.id);
    check("store still IndexedDB after reload", idAfter === "idb", String(idAfter));
    const onEditor = await page.evaluate(() => !!document.getElementById("editor"));
    if (onEditor) {
      await page.waitForFunction(() => !!window.__gpen);
      await page.evaluate(() => window.__gpen.viewReset());
      const inkAfter = await ink();
      check("ink restored from IndexedDB after reload (editor route)", inkAfter > 50, `got ${inkAfter}`);
      await page.evaluate(() => { location.hash = "/"; });
      await page.waitForSelector("#shelf h1");
    } else {
      await page.waitForSelector("#shelf h1");
    }
    const bookOnShelf = await page.evaluate(() =>
      [...document.querySelectorAll("#shelf .book .title")].some((t) => t.textContent.includes("IDB Book")));
    check("book survives reload on IndexedDB", bookOnShelf);
    await ctxB.close();
  } finally {
    await browser.close();
  }
  console.log(failures.length === 0
    ? "IDB-fallback E2E: all checks passed"
    : `IDB-fallback E2E: ${failures.length} FAILURES: ${failures.join(", ")}`);
  return failures.length;
}