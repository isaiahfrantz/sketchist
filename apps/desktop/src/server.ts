/**
 * Tiny static file server for the Electron shell: serves the built web app
 * (apps/web/dist) from a loopback origin so the app gets normal browser
 * behavior (OPFS, fetch, service workers) without a file:// origin. Node-only,
 * no Electron imports — unit-testable in plain Node.
 */
import { createServer, type Server } from "node:http";
import { readFile, stat } from "node:fs/promises";
import { join, normalize, extname } from "node:path";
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
  const root = normalize(rootDir);
  const http = createServer(async (req, res) => {
    try {
      const urlPath = decodeURIComponent((req.url ?? "/").split("?")[0]);
      let filePath = normalize(join(root, urlPath));
      if (!filePath.startsWith(root)) { res.writeHead(403).end("forbidden"); return; }
      let st = await stat(filePath).catch(() => null);
      if (st?.isDirectory()) {
        filePath = join(filePath, "index.html");
        st = await stat(filePath).catch(() => null);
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
