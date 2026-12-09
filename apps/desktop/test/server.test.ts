import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { mkdtemp, mkdir, writeFile } from "node:fs/promises";
import http from "node:http";
import { tmpdir } from "node:os";
import path from "node:path";
import { startStaticServer, type StaticServer } from "../src/server";

let dir: string;
let server: StaticServer;

beforeAll(async () => {
  dir = await mkdtemp(path.join(tmpdir(), "gpen-static-"));
  await mkdir(path.join(dir, "assets"), { recursive: true });
  await writeFile(path.join(dir, "index.html"), "<html>app shell</html>");
  await writeFile(path.join(dir, "assets", "app.js"), "console.log(1);");
  server = await startStaticServer(dir);
});
afterAll(async () => { await server.close(); });

describe("static server", () => {
  it("serves index.html at / with the right mime", async () => {
    const res = await fetch(server.url);
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toContain("text/html");
    expect(await res.text()).toContain("app shell");
  });
  it("serves assets with mime types", async () => {
    const res = await fetch(server.url + "assets/app.js");
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toContain("text/javascript");
    expect(await res.text()).toContain("console.log");
  });
  it("SPA-falls back unknown paths to the shell", async () => {
    const res = await fetch(server.url + "b/book-123");
    expect(res.status).toBe(200);
    expect(await res.text()).toContain("app shell");
  });
  it("blocks path traversal", async () => {
    const res = await fetch(server.url.replace(/\/$/, "/") + "..%2f..%2fetc%2fpasswd");
    expect([403, 404]).toContain(res.status);
  });
  it("closes cleanly", async () => {
    const s2 = await startStaticServer(dir);
    await s2.close();
    await expect(fetch(s2.url, { signal: AbortSignal.timeout(500) })).rejects.toThrow();
  });
});

describe("SEC-01 sibling-prefix traversal", () => {
  it("400s malformed percent-encoding instead of 500", async () => {
    const res = await fetch(server.url + "%E0%A4%A");
    expect(res.status).toBe(400);
  });
  it("403s a sibling directory that shares the root prefix", async () => {
    // sibling of `dir`: "<tmp>/gpen-static-XXXX" -> "...-sibling"
    const sibling = dir + "-sibling";
    await mkdir(sibling, { recursive: true });
    await writeFile(path.join(sibling, "secret.txt"), "TOP SECRET");
    const base = path.basename(dir);
    const url = new URL(server.url);
    // literal ".." path (raw http keeps it verbatim)
    const literal = await new Promise<number>((res, rej) => {
      const req = http.request({ host: url.hostname, port: url.port, path: `/../${base}-sibling/secret.txt` }, (r) => { r.resume(); res(r.statusCode!); });
      req.on("error", rej); req.end();
    });
    expect(literal).toBe(403);
    // percent-encoded dot-dot (raw http keeps the encoding verbatim; fetch
    // would normalize %2e%2e client-side)
    const enc = await new Promise<{ code: number; body: string }>((res, rej) => {
      const req = http.request({ host: url.hostname, port: url.port, path: `/%2e%2e/${base}-sibling/secret.txt` }, (r) => {
        let body = "";
        r.on("data", (c) => { body += c; });
        r.on("end", () => res({ code: r.statusCode!, body }));
      });
      req.on("error", rej); req.end();
    });
    expect(enc.code).toBe(403);
    expect(enc.body).not.toContain("TOP SECRET");
  });
});
