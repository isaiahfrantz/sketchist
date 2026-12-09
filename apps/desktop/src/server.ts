/**
 * Tiny static file server for the Electron shell: serves the built web app
 * (apps/web/dist) from a loopback origin so the app gets normal browser
 * behavior (OPFS, fetch, service workers) without a file:// origin. Node-only,
 * no Electron imports — unit-testable in plain Node.
 */
import { createServer, type Server } from "node:http";
import { readFile, stat } from "node:fs/promises";
import { join, resolve, sep, extname } from "node:path";
import { type AddressInfo } from "node:net";

const MIME: Record<string, string> = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".svg": "image/svg+xml",
  ".webp": "image/webp",
  ".woff": "font/woff",
  ".woff2": "font/woff2",
  ".ico": "image/x-icon",
  ".map": "application/json; charset=utf-8",
};

export interface StaticServer {
  url: string;
  port: number;
  close(): Promise<void>;
}

export async function startStaticServer(
  rootDir: string, host = "127.0.0.1", server?: Server,
): Promise<StaticServer> {
  const root = resolve(rootDir);
  const http = createServer(async (req, res) => {
    try {
      let urlPath: string;
      try { urlPath = decodeURIComponent((req.url ?? "/").split("?")[0]); }
      catch { res.writeHead(400).end("bad percent-encoding"); return; } // SEC-02: no 500s
      if (urlPath.includes("\0")) { res.writeHead(403).end("forbidden"); return; }
      // SEC-01: resolve against the root and require a real path-separator
      // boundary, so a sibling dir sharing the root's prefix ("dist-secrets"
      // next to "dist") cannot slip through a bare startsWith check.
      let filePath = resolve(root, "." + urlPath);
      if (filePath !== root && !filePath.startsWith(root + sep)) { res.writeHead(403).end("forbidden"); return; }
      let st = await stat(filePath).catch(() => null);
      if (st?.isDirectory()) {
        const index = resolve(filePath, "index.html");
        if (index !== root && !index.startsWith(root + sep)) { res.writeHead(403).end("forbidden"); return; }
        st = await stat(index).catch(() => null);
        if (st) filePath = index;
      }
      if (!st) { // SPA fallback: unknown paths serve the app shell
        filePath = join(root, "index.html");
        st = await stat(filePath).catch(() => null);
      }
      if (!st) { res.writeHead(404).end("not found"); return; }
      const body = await readFile(filePath);
      res.writeHead(200, {
        "Content-Type": MIME[extname(filePath).toLowerCase()] ?? "application/octet-stream",
        "Content-Length": body.length,
        "Cache-Control": "no-cache",
      });
      res.end(body);
    } catch {
      res.writeHead(500).end("server error");
    }
  });
  const target = server ?? http;
  if (!server) await new Promise<void>((resolve) => http.listen(0, host, resolve));
  else await new Promise<void>((resolve) => (server.listening ? resolve() : server.once("listening", resolve)));
  const port = (target.address() as AddressInfo).port;
  const close = () => new Promise<void>((resolve) => target.close(() => resolve()));
  return { url: `http://${host}:${port}/`, port, close };
}
