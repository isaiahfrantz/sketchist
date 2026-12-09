import { afterAll, afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import http from "node:http";
import { AddressInfo } from "node:net";
import {
  WebDavClient, WebDavError, GoogleDriveClient, DriveError,
  buildDriveAuthUrl, parseDriveTokenFromHash, escapeDriveQuote, constantTimeEqual,
  StorageConfigStore, MemoryStore, defaultStorageConfig, newStorageId,
  zipEntries, TileGrid, PagePersistence,
} from "@gutterpen/engine";

// ---------- a minimal real WebDAV server (in-memory) ----------
interface DavServer {
  server: http.Server;
  port: number;
  files: Map<string, Uint8Array>;
  dirs: Set<string>;
  lastAuth: string | null;
  close(): void;
}

async function startDavServer(auth?: { user: string; pass: string }): Promise<DavServer> {
  const files = new Map<string, Uint8Array>();
  const dirs = new Set<string>([""]);
  let lastAuth: string | null = null;
  const server = http.createServer((req, res) => {
    const url = new URL(req.url ?? "/", "http://localhost");
    const path = decodeURIComponent(url.pathname).replace(/^\/+/, "").replace(/\/+$/, "");
    lastAuth = req.headers.authorization ?? null;
    if (auth) {
      const want = "Basic " + Buffer.from(`${auth.user}:${auth.pass}`, "binary").toString("base64");
      if (lastAuth !== want) { res.writeHead(401).end(); return; }
    }
    const chunks: Buffer[] = [];
    req.on("data", (c) => chunks.push(c));
    req.on("end", () => {
      const body = Buffer.concat(chunks);
      const method = req.method ?? "";
      const parentOf = (p: string) => p.includes("/") ? p.slice(0, p.lastIndexOf("/")) : "";
      if (method === "PROPFIND") {
        if (!dirs.has(path) && !files.has(path)) { res.writeHead(404).end(); return; }
        const entries: string[] = [];
        const prefix = path ? path + "/" : "";
        for (const d of dirs) if (d !== path && d.startsWith(prefix) && !d.slice(prefix.length).includes("/")) entries.push(d);
        for (const f of files.keys()) if (f.startsWith(prefix) && !f.slice(prefix.length).includes("/")) entries.push(f);
        const resp = (href: string, collection: boolean, name?: string) =>
          `<d:response><d:href>${href}</d:href><d:propstat><d:prop>` +
          `<d:resourcetype>${collection ? "<d:collection/>" : ""}</d:resourcetype>` +
          (name ? `<d:displayname>${name}</d:displayname>` : "") +
          `</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>`;
        const xml = '<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">' +
          resp(path || "/", true, "TestDAV") +
          entries.map((e) => resp("/" + e + (dirs.has(e) ? "/" : ""), dirs.has(e))).join("") +
          "</d:multistatus>";
        res.writeHead(207, { "Content-Type": "application/xml" }).end(xml);
        return;
      }
      if (method === "MKCOL") {
        if (dirs.has(path)) { res.writeHead(405).end(); return; }
        if (!dirs.has(parentOf(path))) { res.writeHead(409).end(); return; }
        dirs.add(path);
        res.writeHead(201).end();
        return;
      }
      if (method === "PUT") {
        if (!dirs.has(parentOf(path))) { res.writeHead(409).end(); return; }
        files.set(path, new Uint8Array(body));
        res.writeHead(201).end();
        return;
      }
      if (method === "GET") {
        const f = files.get(path);
        if (!f) { res.writeHead(404).end(); return; }
        res.writeHead(200, { "Content-Type": "application/octet-stream" }).end(Buffer.from(f));
        return;
      }
      if (method === "DELETE") {
        if (!files.delete(path) && !dirs.delete(path)) { res.writeHead(404).end(); return; }
        res.writeHead(204).end();
        return;
      }
      res.writeHead(405).end();
    });
  });
  // listen on an ephemeral port (address() is null until the listening event)
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const port = (server.address() as AddressInfo).port;
  return { server, port, files, dirs, get lastAuth() { return lastAuth; }, close: () => server.close() };
}

let dav: DavServer;
let davAuth: DavServer;
beforeAll(async () => {
  dav = await startDavServer();
  davAuth = await startDavServer({ user: "alice", pass: "s3cret" });
});
afterAll(() => { dav.close(); davAuth.close(); });

describe("WebDavClient (against a real server)", () => {
  it("test() connects and reports the display name", async () => {
    const c = new WebDavClient({ baseUrl: `http://127.0.0.1:${dav.port}/` });
    expect(await c.test()).toBe("TestDAV");
  });
  it("test() reports auth failure readably", async () => {
    const c = new WebDavClient({ baseUrl: `http://127.0.0.1:${davAuth.port}/`, username: "alice", password: "wrong" });
    await expect(c.test()).rejects.toThrow(/authentication failed/);
  });
  it("auth header is sent when configured", async () => {
    const c = new WebDavClient({ baseUrl: `http://127.0.0.1:${davAuth.port}/`, username: "alice", password: "s3cret" });
    expect(await c.test()).toBe("TestDAV");
    expect(davAuth.lastAuth).toBe("Basic " + Buffer.from("alice:s3cret", "binary").toString("base64"));
  });
  it("mkdirp creates nested dirs; write/read/remove round-trips; list works", async () => {
    const c = new WebDavClient({ baseUrl: `http://127.0.0.1:${dav.port}/` });
    await c.mkdirp("gutterpen/books");
    expect(dav.dirs.has("gutterpen")).toBe(true);
    expect(dav.dirs.has("gutterpen/books")).toBe(true);
    // idempotent
    await c.mkdirp("gutterpen/books");
    const data = new Uint8Array([1, 2, 3, 4, 5]);
    await c.write("gutterpen/books/test.cbz", data);
    const back = await c.read("gutterpen/books/test.cbz");
    expect(back).toEqual(data);
    expect(await c.read("gutterpen/nope.bin")).toBeNull();
    const listing = await c.list("gutterpen/books");
    expect(listing.some((h) => h.includes("test.cbz"))).toBe(true);
    await c.remove("gutterpen/books/test.cbz");
    expect(await c.read("gutterpen/books/test.cbz")).toBeNull();
  });
  it("unreachable server throws a readable error", async () => {
    const c = new WebDavClient({ baseUrl: "http://127.0.0.1:1/" });
    await expect(c.test()).rejects.toThrow(WebDavError);
  });
});

// ---------- Google Drive (mocked fetch) ----------
describe("GoogleDriveClient (mocked fetch)", () => {
  const originalFetch = globalThis.fetch;
  afterEach(() => vi.unstubAllGlobals());

  it("buildDriveAuthUrl carries client_id/redirect/scope/response_type", () => {
    const u = buildDriveAuthUrl("cid.apps.googleusercontent.com", "https://app.example/");
    expect(u).toContain("client_id=cid.apps.googleusercontent.com");
    expect(u).toContain("response_type=token");
    expect(u).toContain(encodeURIComponent("https://www.googleapis.com/auth/drive.file"));
    expect(u).toContain("redirect_uri=https%3A%2F%2Fapp.example%2F");
  });
  it("parseDriveTokenFromHash extracts the token", () => {
    expect(parseDriveTokenFromHash("#access_token=ya29.x&expires_in=3599&token_type=Bearer"))
      .toEqual({ accessToken: "ya29.x", expiresIn: 3599 });
    expect(parseDriveTokenFromHash("#/b/book-1")).toBeNull();
  });
  it("test() reports the account email (Drive v3 /about?fields=user)", async () => {
    vi.stubGlobal("fetch", vi.fn(async (url: string) => {
      // BUG-02: the exact v3 about endpoint (the old /about/user 404s)
      expect(String(url)).toBe("https://www.googleapis.com/drive/v3/about?fields=user");
      return new Response(JSON.stringify({ user: { emailAddress: "artist@example.com" } }), { status: 200 });
    }));
    const c = new GoogleDriveClient("tok");
    expect(await c.test()).toContain("artist@example.com");
  });
  it("uploadFile hits the multipart upload host (BUG-02)", async () => {
    vi.stubGlobal("fetch", vi.fn(async (url: string) => {
      expect(String(url)).toBe(
        "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id");
      return new Response(JSON.stringify({ id: "file-1" }), { status: 200 });
    }));
    const c = new GoogleDriveClient("tok");
    expect(await c.uploadFile("a.png", new Uint8Array([1]), "image/png", "folder-1")).toBe("file-1");
  });
  it("ensureFolder finds an existing folder, else creates one", async () => {
    const calls: string[] = [];
    vi.stubGlobal("fetch", vi.fn(async (url: string, init?: RequestInit) => {
      calls.push(`${init?.method ?? "GET"} ${url}`);
      if ((init?.method ?? "GET") === "GET")
        return new Response(JSON.stringify({ files: [{ id: "folder-1", name: "gutterpen" }] }), { status: 200 });
      return new Response(JSON.stringify({ id: "new-folder" }), { status: 200 });
    }));
    const c = new GoogleDriveClient("tok");
    expect(await c.ensureFolder("gutterpen")).toBe("folder-1");
    // now make the lookup come up empty -> create path
    vi.stubGlobal("fetch", vi.fn(async (_url: string, init?: RequestInit) => {
      if ((init?.method ?? "GET") === "GET")
        return new Response(JSON.stringify({ files: [] }), { status: 200 });
      return new Response(JSON.stringify({ id: "new-folder" }), { status: 200 });
    }));
    expect(await c.ensureFolder("gutterpen")).toBe("new-folder");
  });
  it("uploadFile sends multipart with meta + bytes", async () => {
    let capturedBody: Uint8Array | null = null;
    let capturedType = "";
    vi.stubGlobal("fetch", vi.fn(async (_url: string, init?: RequestInit) => {
      capturedType = String((init?.headers as Record<string, string>)["Content-Type"]);
      capturedBody = new Uint8Array(init!.body as ArrayBuffer);
      return new Response(JSON.stringify({ id: "file-9" }), { status: 200 });
    }));
    const c = new GoogleDriveClient("tok");
    const id = await c.uploadFile("book.cbz", new Uint8Array([137, 80, 78, 71]), "application/vnd.comicbook+zip", "folder-1");
    expect(id).toBe("file-9");
    expect(capturedType).toContain("multipart/related; boundary=");
    const text = new TextDecoder().decode(capturedBody!);
    expect(text).toContain('"name":"book.cbz"');
    expect(text).toContain('"parents":["folder-1"]');
    expect(capturedBody!.some((b) => b === 137)).toBe(true);
  });
  it("401 surfaces as a reconnect hint", async () => {
    vi.stubGlobal("fetch", vi.fn(async () => new Response("", { status: 401 })));
    const c = new GoogleDriveClient("expired");
    await expect(c.test()).rejects.toThrow(/reconnect/);
    void DriveError;
  });
  it("restores fetch after mocking", () => {
    expect(globalThis.fetch).toBe(originalFetch);
  });
});

describe("StorageConfigStore", () => {
  it("add as many as wanted; save replaces; remove works", async () => {
    const store = new MemoryStore();
    const cfgs = new StorageConfigStore(store);
    expect(await cfgs.list()).toEqual([]);
    const a = defaultStorageConfig("local");
    const b = { ...defaultStorageConfig("webdav"), name: "Nextcloud", config: { baseUrl: "https://nc.example/dav/" } };
    await cfgs.save(a);
    await cfgs.save(b);
    let all = await cfgs.list();
    expect(all.map((c) => c.name)).toEqual(["Local disk", "Nextcloud"]);
    expect(all[0].dir).toBe("");            // local has no remote dir
    expect(all[1].dir).toBe("gutterpen");   // external default
    b.name = "Nextcloud (work)";
    await cfgs.save(b);
    all = await cfgs.list();
    expect(all).toHaveLength(2);
    expect(all[1].name).toBe("Nextcloud (work)");
    await cfgs.remove(a.id);
    expect((await cfgs.list()).map((c) => c.id)).toEqual([b.id]);
    expect(newStorageId()).not.toBe(newStorageId());
  });
});

describe("zipEntries", () => {
  it("zips deterministically", () => {
    const z1 = zipEntries({ b: new Uint8Array([2]), a: new Uint8Array([1]) });
    const z2 = zipEntries({ a: new Uint8Array([1]), b: new Uint8Array([2]) });
    expect(z1).toEqual(z2);
    expect(z1[0]).toBe(0x50); // zip magic PK
  });
});

describe("SEC-05 Drive OAuth state + query escaping", () => {
  it("buildDriveAuthUrl carries the state nonce and parse verifies it", () => {
    const url = buildDriveAuthUrl("cid", "https://app.example/cb", undefined, "nonce-42");
    expect(url).toContain("state=nonce-42");
    const hash = "#access_token=tok&expires_in=60&state=nonce-42";
    expect(parseDriveTokenFromHash(hash, "nonce-42")?.accessToken).toBe("tok");
    expect(parseDriveTokenFromHash(hash, "nonce-99")).toBeNull();
    expect(parseDriveTokenFromHash("#access_token=tok&expires_in=60", "nonce-42")).toBeNull();
    expect(parseDriveTokenFromHash(hash)?.accessToken).toBe("tok"); // no expectation = legacy
  });
  it("escapeDriveQuote escapes backslashes before quotes", () => {
    expect(escapeDriveQuote("My\\Comic's")).toBe("My\\\\Comic\\'s");
    expect(escapeDriveQuote("plain")).toBe("plain");
  });
  it("constantTimeEqual is exact-length equality", () => {
    expect(constantTimeEqual("abc", "abc")).toBe(true);
    expect(constantTimeEqual("abc", "abd")).toBe(false);
    expect(constantTimeEqual("abc", "abcd")).toBe(false);
  });
});

describe("IMP-03 list(dir) contract", () => {
  it("lists everything for empty dir, contents per dir, siblings isolated", async () => {
    const s = new MemoryStore();
    await s.write("docs/a.png", new Uint8Array(1));
    await s.write("docs/b.png", new Uint8Array(1));
    await s.write("docs2/c.png", new Uint8Array(1));
    await s.write("docs-other/d.png", new Uint8Array(1));
    await s.write("top.json", new Uint8Array(1));
    expect((await s.list("")).sort()).toEqual(
      ["docs-other/d.png", "docs/a.png", "docs/b.png", "docs2/c.png", "top.json"]);
    expect((await s.list("docs")).sort()).toEqual(["docs/a.png", "docs/b.png"]);
    expect((await s.list("docs/")).sort()).toEqual(["docs/a.png", "docs/b.png"]);
    expect(await s.list("docs2")).toEqual(["docs2/c.png"]);
    expect(await s.list("nonexistent")).toEqual([]);
  });
});

describe("BUG-06 saveNow retry keeps dirty tiles", () => {
  it("a failed write stays pending and is written by the next saveNow", async () => {
    const inner = new MemoryStore();
    let fail = true;
    const store = {
      read: (p: string) => inner.read(p),
      write: async (p: string, b: Uint8Array) => {
        if (fail && p.includes("tiles/")) { fail = false; throw new Error("io down"); }
        return inner.write(p, b);
      },
      remove: (p: string) => inner.remove(p),
      list: (p: string) => inner.list(p),
    };
    const codec = {
      encode: async (d: Uint8ClampedArray) => new Uint8Array(d),
      decode: async (b: Uint8Array) => ({ width: 1, height: 1, data: new Uint8ClampedArray(b) }),
    };
    const grid = new TileGrid({ width: 64, height: 64 });
    grid.setPixel(3, 3, 10, 10, 10, 255);
    const persist = new PagePersistence(() => ({ docId: "d1", grid }), store, codec, { debounceMs: 1e9 });
    persist.markDirty([grid.tileKey(0, 0)]);
    expect(await persist.saveNow()).toBe(false); // first pass fails on the tile
    expect(await persist.saveNow()).toBe(true);  // retry writes it
    expect((await inner.list("docs/d1/tiles")).length).toBeGreaterThan(0);
  });
});
