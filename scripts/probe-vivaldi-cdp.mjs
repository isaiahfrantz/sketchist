/**
 * Vivaldi probe via CDP port — this Vivaldi build hangs under playwright's
 * pipe-launch (and native --headless), but headed + --remote-debugging-port
 * works. Usage:
 *
 *   vivaldi-bin --no-sandbox --remote-debugging-port=9333 \
 *     --user-data-dir=/tmp/viv-profile <stylus-lab-url>
 *   node scripts/probe-vivaldi-cdp.mjs [cdpUrl] [labUrl]
 *
 * Writes docs/testing/probes/linux-vivaldi-<date>.json like probe-browsers.mjs.
 */
import { chromium } from "playwright-core";
import { writeFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const cdpUrl = process.argv[2] ?? "http://127.0.0.1:9333";
const labUrl = process.argv[3] ?? "http://127.0.0.1:35685/";
const date = new Date().toISOString().slice(0, 10);

const browser = await chromium.connectOverCDP(cdpUrl);
try {
  const context = browser.contexts()[0] ?? (await browser.newContext());
  const origin = new URL(labUrl).origin;
  // pages()[0] may be a Vivaldi extension page — prefer one on our origin
  const page = context.pages().find((p) => p.url().startsWith(origin)) ?? (await context.newPage());
  await page.goto(labUrl);
  await page.waitForSelector("#btnExport", { timeout: 15000 });
  // NOTE: download events don't fire over connectOverCDP (playwright only
  // intercepts downloads for browsers it launched). Detect the same capability
  // fields the export would carry, straight from the page.
  const json = await page.evaluate(() => {
    const PET = typeof PointerEvent === "function" ? PointerEvent.prototype : undefined;
    return {
      app: "gutterpen-stylus-lab",
      method: "cdp-evaluate",
      generatedAt: new Date().toISOString(),
      userAgent: navigator.userAgent,
      platform: navigator.platform,
      devicePixelRatio: window.devicePixelRatio,
      maxTouchPoints: navigator.maxTouchPoints,
      capabilities: {
        pointerEvents: typeof PointerEvent === "function",
        coalesced: !!PET && "getCoalescedEvents" in PET,
        predicted: !!PET && "getPredictedEvents" in PET,
        altAzTilt: !!PET && "altitudeAngle" in PET,
        rawUpdate: "onpointerrawupdate" in window,
        secureContext: !!window.isSecureContext,
      },
    };
  });
  const out = path.join(repo, "docs/testing/probes", `linux-vivaldi-${date}.json`);
  writeFileSync(out, JSON.stringify(json, null, 2) + "\n");
  console.log("VIVALDI PROBE OK ->", path.relative(repo, out));
  console.log("version:", browser.version());
  console.log("capabilities:", JSON.stringify(json.capabilities));
  console.log("userAgent:", json.userAgent);
} finally {
  await browser.close();
}
