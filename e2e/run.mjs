/**
 * E2E runner: serves the production build of apps/web (vite preview) and runs
 * browser specs against it. Usage:
 *   pnpm build && node e2e/run.mjs [spec.mjs ...]
 * Specs export `runSpec({ url, browser })`. Browser selection: GPEN_E2E_BROWSER
 * env or the first existing Chromium-family binary (edge/brave/vivaldi/chrome).
 */
import { spawn } from "node:child_process";
import { existsSync, readdirSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const web = path.join(root, "apps/web");
const viteBin = path.join(web, "node_modules/.bin/vite");
if (!existsSync(viteBin)) {
  console.error("apps/web/node_modules/.bin/vite missing — run `pnpm install` first");
  process.exit(1);
}
if (!existsSync(path.join(web, "dist/index.html"))) {
  console.error("apps/web/dist missing — run `pnpm build` first");
  process.exit(1);
}

const PORT = Number(process.env.GPEN_E2E_PORT ?? 5199);
const child = spawn(viteBin, ["preview", "--port", String(PORT), "--strictPort"], {
  cwd: web, stdio: ["ignore", "pipe", "pipe"],
});
child.stdout.on("data", () => {});
child.stderr.on("data", () => {});

const url = `http://localhost:${PORT}/`;
let up = false;
for (let i = 0; i < 60 && !up; i++) {
  try { const r = await fetch(url); up = r.ok; } catch { /* not up yet */ }
  if (!up) await new Promise((r) => setTimeout(r, 200));
}
if (!up) { console.error(`vite preview never came up on :${PORT}`); child.kill(); process.exit(1); }

const specs = process.argv.slice(2);
const here = path.dirname(fileURLToPath(import.meta.url));
const allSpecs = readdirSync(here)
  .filter((f) => f.endsWith(".mjs") && f !== "run.mjs" && !f.startsWith("debug"))
  .sort();
let failed = 0;
for (const spec of specs.length ? specs : allSpecs) {
  try {
    const { runSpec } = await import(new URL(`./${spec}`, import.meta.url));
    await runSpec({ url });
  } catch (e) {
    failed = 1;
    console.error(`\nE2E FAILED (${spec}):`, e?.message ?? e);
    // keep going: one failing spec shouldn't hide the others' results
  }
}
child.kill("SIGTERM");
process.exit(failed);