/**
 * Storage E2E (DESIGN §5.1): #/storage setup page (platform-appropriate
 * kinds, local default), WebDAV add -> test connection -> target dir created
 * (asserted server-side), book CBZ export INTO the WebDAV system (asserted
 * server-side), email/share fallback download, full backup zip, GDrive
 * config gating, iCloud hidden off-iOS, no-CORS WebDAV server fails with an
 * actionable CORS explanation (browser fetch is CORS-bound; desktop proxies).
 */
import { chromium } from "playwright-core";
import { existsSync } from "node:fs";
import http from "node:http";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

const require = createRequire(fileURLToPath(new URL("../packages/engine/package.json", import.meta.url)));
const { unzipSync } = require("fflate");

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

// ---------- minimal WebDAV server (in-memory); noCors simulates a server
// that never answers the CORS preflight (the common real-world case) ----------
function startDav(noCors = false) {
  const files = new Map();
  const dirs = new Set([""]);
  const server = http.createServer((req, res) => {
    const cors = noCors ? {} : {
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Methods": "PROPFIND, MKCOL, PUT, GET, DELETE, OPTIONS",
      "Access-Control-Allow-Headers": "Authorization, Content-Type, Depth",
    };
    if (req.method === "OPTIONS") { res.writeHead(noCors ? 405 : 204, cors).end(); return; }
    const path = decodeURIComponent(new URL(req.url ?? "/", "http://x").pathname)
      .replace(/^\/+/, "").replace(/\/+$/, "");
    const parentOf = (p) => (p.includes("/") ? p.slice(0, p.lastIndexOf("/")) : "");
    const chunks = [];
    req.on("data", (c) => chunks.push(c));
    req.on("end", () => {
      const body = Buffer.concat(chunks);
      const m = req.method;
      if (m === "PROPFIND") {
        if (!dirs.has(path) && !files.has(path)) { res.writeHead(404, cors).end(); return; }
        const prefix = path ? path + "/" : "";
        const entries = [];
        for (const d of dirs) if (d && d !== path && d.startsWith(prefix) && !d.slice(prefix.length).includes("/")) entries.push([d, true]);
        for (const f of files.keys()) if (f.startsWith(prefix) && !f.slice(prefix.length).includes("/")) entries.push([f, false]);
        const resp = (href, coll, name) =>
          `<d:response><d:href>${href}</d:href><d:propstat><d:prop>` +
          `<d:resourcetype>${coll ? "<d:collection/>" : ""}</d:resourcetype>` +
          (name ? `<d:displayname>${name}</d:displayname>` : "") +
          `</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>`;
        const xml = '<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">' +
          resp("/", true, "E2E Dav") +
          entries.map(([e, c]) => resp("/" + e + (c ? "/" : ""), c)).join("") +
          "</d:multistatus>";
        res.writeHead(207, { ...cors, "Content-Type": "application/xml" }).end(xml);
        return;
      }
      if (m === "MKCOL") {
        if (dirs.has(path)) { res.writeHead(405, cors).end(); return; }
        if (!dirs.has(parentOf(path))) { res.writeHead(409, cors).end(); return; }
        dirs.add(path);
        res.writeHead(201, cors).end();
        return;
      }
      if (m === "PUT") {
        if (!dirs.has(parentOf(path))) { res.writeHead(409, cors).end(); return; }
        files.set(path, new Uint8Array(body));
        res.writeHead(201, cors).end();
        return;
      }
      if (m === "GET") {
        const f = files.get(path);
        if (!f) { res.writeHead(404, cors).end(); return; }
        res.writeHead(200, { ...cors, "Content-Type": "application/octet-stream" }).end(Buffer.from(f));
        return;
      }
      if (m === "DELETE") {
        if (!files.delete(path) && !dirs.delete(path)) { res.writeHead(404, cors).end(); return; }
        res.writeHead(204, cors).end();
        return;
      }
      res.writeHead(405, cors).end();
    });
  });
  return new Promise((resolve) => {
    server.listen(0, "127.0.0.1", () => {
      const port = server.address().port;
      resolve({ server, port, files, dirs, close: () => server.close() });
    });
  });
}

export async function runSpec({ url }) {
  failures.length = 0;
  const exe = BROWSER_CANDIDATES.find((b) => existsSync(b));
  if (!exe) throw new Error("no Chromium-family browser found (set GPEN_E2E_BROWSER)");
  console.log(`Storage E2E browser: ${exe}`);
  const dav = await startDav();
  const browser = await chromium.launch({ executablePath: exe, headless: true, args: ["--no-sandbox"] });
  try {
    const context = await browser.newContext({ viewport: { width: 1280, height: 900 }, acceptDownloads: true });
    const page = await context.newPage();
    await page.goto(url);
    await page.waitForSelector("#shelf h1");

    // ---------- 1. storage page + platform-appropriate kinds ----------
    await page.click("[data-storage-link]");
    await page.waitForSelector("h1:has-text('Storage')");
    await page.click("[data-add-storage]");
    await page.waitForSelector("[data-kind='local']");
    const kinds = await page.evaluate(() =>
      [...document.querySelectorAll("[data-kind]")].map((b) => b.getAttribute("data-kind")));
    check("kinds: local+webdav+gdrive on desktop, no icloud", 
      kinds.includes("local") && kinds.includes("webdav") && kinds.includes("gdrive") && !kinds.includes("icloud"),
      JSON.stringify(kinds));
    check("local is the default selection",
      (await page.evaluate(() => document.querySelector("[data-kind].active")?.getAttribute("data-kind"))) === "local");

    // ---------- 2. add WebDAV: test connection creates the dir ----------
    await page.click("[data-kind='webdav']");
    await page.fill("[data-dav-url]", `http://127.0.0.1:${dav.port}/`);
    check("dir field defaults to gutterpen",
      (await page.inputValue("[data-storage-dir]")) === "gutterpen");
    await page.click("[data-test-connection]");
    await page.waitForFunction(() =>
      (document.querySelector("[data-test-msg]")?.textContent ?? "").includes("ready"), { timeout: 8000 });
    check("test connection reports ready", true);
    check("target dir created on the server", dav.dirs.has("gutterpen"),
      JSON.stringify([...dav.dirs]));
    await page.fill("input[placeholder='WebDAV']", "E2E Dav"); // name field placeholder = kind label
    await page.click("[data-save-storage]");
    await page.waitForSelector("[data-storage-id]");
    check("WebDAV system saved to the list", true);

    // ---------- 2b. no-CORS server → actionable CORS explanation ----------
    const davNo = await startDav(true);
    await page.click("[data-add-storage]");
    await page.click("[data-kind='webdav']");
    await page.fill("[data-dav-url]", `http://127.0.0.1:${davNo.port}/`);
    await page.click("[data-test-connection]");
    await page.waitForFunction(() =>
      (document.querySelector("[data-test-msg]")?.textContent ?? "").includes("CORS"), { timeout: 8000 });
    check("no-CORS server fails with actionable CORS message", true);
    await page.keyboard.press("Escape");
    davNo.close();

    // ---------- 3. GDrive config gating ----------
    await page.click("[data-add-storage]");
    await page.click("[data-kind='gdrive']");
    await page.fill("[data-gdrive-client]", "fake-client-id.apps.googleusercontent.com");
    await page.click("[data-save-storage]");
    // wait for the gdrive CARD specifically (the webdav card already matches)
    await page.waitForFunction(() =>
      [...document.querySelectorAll("[data-storage-id]")].some((c) => c.textContent.includes("Google Drive")),
      { timeout: 8000 });
    // wait for the NOTE itself, not just the card (the note renders a tick later under load)
    await page.waitForFunction(() => {
      const cards = [...document.querySelectorAll("[data-storage-id]")];
      const card = cards.find((c) => c.textContent.includes("Google Drive"));
      return !!card?.textContent.includes("not connected");
    }, { timeout: 8000 });
    const gdriveNote = await page.evaluate(() => {
      const cards = [...document.querySelectorAll("[data-storage-id]")];
      const card = cards.find((c) => c.textContent.includes("Google Drive"));
      return card?.textContent ?? "";
    });
    check("gdrive saved with not-connected note", gdriveNote.includes("not connected"), gdriveNote.slice(0, 120));
    // test connection without a token -> friendly failure
    const testBtn = await page.evaluateHandle(() => {
      const cards = [...document.querySelectorAll("[data-storage-id]")];
      const card = cards.find((c) => c.textContent.includes("Google Drive"));
      const btn = card && [...card.querySelectorAll("button")].find((b) => b.textContent.includes("Test connection"));
      return btn ?? null;
    });
    const btnEl = testBtn.asElement();
    if (!btnEl) throw new Error("gdrive test button not found");
    await btnEl.click();
    await page.waitForFunction(() =>
      (document.querySelector("#status")?.textContent ?? "").includes("not connected"), { timeout: 5000 });
    check("gdrive test without token fails readably", true);
    await page.keyboard.press("Escape");

    // ---------- 4. book export INTO WebDAV ----------
    await page.evaluate(() => { location.hash = "/"; });
    await page.waitForSelector(".newbook");
    await page.click(".newbook");
    await page.fill(".modal input[type=text]", "Storage Export");
    await page.click('[data-template="single"]');
    await page.click("[data-create]");
    await page.waitForSelector("#editor");
    await page.waitForFunction(() => !!window.__gpen);
    await page.evaluate(() => window.__gpen.editor.saveAll());
    await page.click("[data-export]");
    await page.waitForSelector("[data-export-dest]");
    const destOptions = await page.evaluate(() =>
      [...document.querySelectorAll("[data-export-dest] option")].map((o) => o.textContent));
    check("export dropdown lists download + configured systems",
      destOptions.some((o) => o.includes("Download")) && destOptions.some((o) => o.includes("E2E Dav")),
      JSON.stringify(destOptions));
    check("add-storage link present in export dialog",
      (await page.locator("[data-add-storage-link]").count()) === 1);
    await page.selectOption("[data-export-dest]", { label: "E2E Dav" });
    await page.click("[data-export-cbz]");
    await page.waitForFunction(() =>
      (document.querySelector("#msg")?.textContent ?? "") === "exported", { timeout: 20000 });
    const cbzNames = [...dav.files.keys()];
    check("CBZ written into the WebDAV target dir",
      cbzNames.some((n) => n.startsWith("gutterpen/") && n.endsWith(".cbz")), JSON.stringify(cbzNames));
    const cbzEntry = cbzNames.find((n) => n.startsWith("gutterpen/") && n.endsWith(".cbz"));
    const unzipped = cbzEntry ? unzipSync(dav.files.get(cbzEntry)) : {};
    check("exported CBZ is a valid archive", Object.keys(unzipped).length >= 1, JSON.stringify(Object.keys(unzipped)));

    // ---------- 5. email/share fallback (headless: download) ----------
    const [dl] = await Promise.all([
      page.waitForEvent("download", { timeout: 20000 }),
      page.click("[data-export-share]"),
    ]);
    check("share fallback downloads the CBZ", dl.suggestedFilename().endsWith(".cbz"), dl.suggestedFilename());
    await page.keyboard.press("Escape");

    // ---------- 6. full backup (download + to WebDAV) ----------
    await page.evaluate(() => { location.hash = "/storage"; });
    await page.waitForSelector("[data-backup-now]");
    const [dl2] = await Promise.all([
      page.waitForEvent("download", { timeout: 30000 }),
      page.click("[data-backup-now]"),
    ]);
    check("full backup downloads as zip", dl2.suggestedFilename().endsWith(".zip"), dl2.suggestedFilename());
    const backupPath = await dl2.path();
    const { readFileSync } = await import("node:fs");
    const backupFiles = unzipSync(new Uint8Array(readFileSync(backupPath)));
    const backupNames = Object.keys(backupFiles);
    check("backup zip contains library+books+docs, excludes storage config",
      backupNames.some((n) => n.startsWith("library/")) && backupNames.some((n) => n.startsWith("books/")) &&
      !backupNames.some((n) => n.startsWith("storage/")),
      JSON.stringify(backupNames.slice(0, 6)));
    // backup to the WebDAV system
    await page.selectOption("[data-backup-dest]", { label: "E2E Dav" });
    await page.click("[data-backup-now]");
    await page.waitForFunction(() =>
      [...document.querySelectorAll("#status")].some((s) => (s.textContent ?? "").includes("backup complete")), { timeout: 30000 });
    check("backup written to WebDAV target",
      [...dav.files.keys()].some((n) => n.startsWith("gutterpen/") && n.endsWith(".zip")),
      JSON.stringify([...dav.files.keys()]));
  } finally {
    await browser.close();
    dav.close();
  }

  if (failures.length) throw new Error(`${failures.length} check(s) failed: ${failures.join("; ")}`);
  console.log("Storage E2E: all checks passed");
}
