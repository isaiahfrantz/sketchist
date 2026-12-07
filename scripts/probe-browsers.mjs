/**
 * Linux web-version test: open stylus-lab in every installed Chromium-family
 * browser, export the probe JSON (capabilities + environment), save it under
 * docs/testing/probes/, and print a capability table for the device matrix.
 *
 *   node scripts/probe-browsers.mjs
 */
import { chromium } from "playwright-core";
import { createRequire } from "node:module";
import { writeFileSync, mkdirSync, existsSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const require = createRequire(fileURLToPath(new URL("../apps/desktop/package.json", import.meta.url)));
const { startStaticServer } = require("./dist/server.js");

const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const labDist = path.join(repo, "apps/stylus-lab/dist");
if (!existsSync(path.join(labDist, "index.html"))) {
  console.error("stylus-lab dist missing — run `pnpm build` first");
  process.exit(1);
}

const BROWSERS = [
  { name: "Edge", exe: "/usr/bin/microsoft-edge" },
  { name: "Brave", exe: "/usr/bin/brave-browser" },
  { name: "Vivaldi", exe: "/usr/bin/vivaldi-stable" },
  { name: "Chrome", exe: "/usr/bin/google-chrome" },
  { name: "Chromium", exe: "/usr/bin/chromium" },
].filter((b) => existsSync(b.exe));

const server = await startStaticServer(labDist);
console.log(`stylus-lab served at ${server.url}`);
const date = new Date().toISOString().slice(0, 10);
const rows = [];

try {
  for (const { name, exe } of BROWSERS) {
    const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
    try {
      const page = await browser.newPage();
      await page.goto(server.url);
      await page.waitForSelector("#btnExport");
      const [download] = await Promise.all([
        page.waitForEvent("download", { timeout: 10000 }),
        page.click("#btnExport"),
      ]);
      const file = await download.path();
      const json = JSON.parse(await (await import("node:fs/promises")).readFile(file, "utf8"));
      const out = path.join(repo, "docs/testing/probes", `linux-${name.toLowerCase()}-${date}.json`);
      mkdirSync(path.dirname(out), { recursive: true });
      writeFileSync(out, JSON.stringify(json, null, 2) + "\n");
      rows.push({ name, version: browser.version(), ...json });
      console.log(`probed ${name} ${browser.version()} -> ${path.relative(repo, out)}`);
    } finally {
      await browser.close();
    }
  }
} finally {
  await server.close();
}

console.log("\n== capabilities ==");
const cap = (c, k) => (c?.[k] ? "yes" : "NO ");
console.log(["browser", "version", "pointerEvents", "coalesced", "predicted", "altAzTilt", "rawUpdate", "secureCtx", "dpr"].join("\t"));
for (const r of rows) {
  console.log([
    r.name, r.version, cap(r.capabilities, "pointerEvents"), cap(r.capabilities, "coalesced"),
    cap(r.capabilities, "predicted"), cap(r.capabilities, "altAzTilt"), cap(r.capabilities, "rawUpdate"),
    cap(r.capabilities, "secureContext"), r.devicePixelRatio,
  ].join("\t"));
}
console.log("\nuserAgent sample:", rows[0]?.userAgent);
