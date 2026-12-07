/**
 * WebDAV storage provider (DESIGN.md §5.1 backend 3). DOM-free: plain fetch,
 * works in browser and Node (unit-tested against a real server). Covers
 * Nextcloud/Koofr/any WebDAV host. Paths are relative to the server root;
 * the app scopes them under its configured directory (default "gutterpen").
 */

export interface WebDavOptions {
  /** server root, e.g. https://cloud.example.com/remote.php/dav/files/user/ */
  baseUrl: string;
  username?: string;
  password?: string;
}

export class WebDavError extends Error {}

/** Join base + path with per-segment encoding; keeps trailing-slash semantics. */
function davUrl(baseUrl: string, path: string): string {
  const base = baseUrl.replace(/\/+$/, "");
  const clean = path.replace(/^\/+/, "").split("/").filter(Boolean);
  const encoded = clean.map(encodeURIComponent).join("/");
  return encoded ? `${base}/${encoded}` : `${base}/`;
}

function base64(s: string): string {
  const bytes = new TextEncoder().encode(s);
  let bin = "";
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin); // browser + Node ≥16
}

function authHeader(opts: WebDavOptions): Record<string, string> {
  if (!opts.username) return {};
  return { Authorization: `Basic ${base64(`${opts.username}:${opts.password ?? ""}`)}` };
}

async function davFetch(opts: WebDavOptions, path: string, init: RequestInit): Promise<Response> {
  const res = await fetch(davUrl(opts.baseUrl, path), {
    ...init,
    headers: { ...authHeader(opts), ...(init.headers as Record<string, string> | undefined) },
  });
  return res;
}

/** Minimal XML helpers (no DOM parser — these responses are machine-generated). */
function xmlDecode(s: string): string {
  return s
    .replace(/&amp;/g, "&").replace(/&lt;/g, "<").replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"').replace(/&apos;/g, "'");
}
function hrefs(xml: string): string[] {
  const out: string[] = [];
  const re = /<[^>]*href[^>]*>([^<]*)<\/[^>]*href>/gi;
  let m: RegExpExecArray | null;
  while ((m = re.exec(xml))) out.push(xmlDecode(m[1]));
  return out;
}
function isCollection(xml: string): boolean {
  return /<(?:[A-Za-z0-9]+:)?collection\s*\/?>/i.test(xml);
}

export class WebDavClient {
  constructor(private opts: WebDavOptions) {}

  /** Test connectivity: PROPFIND the base. Throws WebDavError with a readable cause. */
  async test(): Promise<string> {
    let res: Response;
    try {
      res = await davFetch(this.opts, "", {
        method: "PROPFIND",
        headers: { Depth: "0", "Content-Type": "application/xml" },
        body: '<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:displayname/></d:prop></d:propfind>',
      });
    } catch (e) {
      throw new WebDavError(`cannot reach server: ${(e as Error).message}`);
    }
    if (res.status === 401 || res.status === 403)
      throw new WebDavError(`authentication failed (HTTP ${res.status})`);
    if (!res.ok && res.status !== 207)
      throw new WebDavError(`unexpected HTTP ${res.status}`);
    const xml = await res.text();
    const m = /<[^>]*displayname[^>]*>([^<]*)</i.exec(xml);
    return m ? xmlDecode(m[1]) || "WebDAV server" : "WebDAV server";
  }

  /** Create a directory (and parents). Tolerates "already exists". */
  async mkdirp(dir: string): Promise<void> {
    const parts = dir.replace(/^\/+|\/+$/g, "").split("/").filter(Boolean);
    let cur = "";
    for (const part of parts) {
      cur = cur ? `${cur}/${part}` : part;
      const res = await davFetch(this.opts, cur + "/", { method: "MKCOL" });
      // 201 created; 405 = method not allowed => already exists (fine)
      if (!res.ok && res.status !== 405 && res.status !== 201)
        throw new WebDavError(`MKCOL ${cur} failed: HTTP ${res.status}`);
    }
  }

  async write(path: string, bytes: Uint8Array): Promise<void> {
    const res = await davFetch(this.opts, path, {
      method: "PUT",
      headers: { "Content-Type": "application/octet-stream" },
      body: bytes.slice().buffer as ArrayBuffer,
    });
    if (!res.ok && res.status !== 201 && res.status !== 204)
      throw new WebDavError(`PUT ${path} failed: HTTP ${res.status}`);
  }

  async read(path: string): Promise<Uint8Array | null> {
    const res = await davFetch(this.opts, path, { method: "GET" });
    if (res.status === 404) return null;
    if (!res.ok) throw new WebDavError(`GET ${path} failed: HTTP ${res.status}`);
    return new Uint8Array(await res.arrayBuffer());
  }

  async remove(path: string): Promise<void> {
    const res = await davFetch(this.opts, path, { method: "DELETE" });
    if (!res.ok && res.status !== 204 && res.status !== 404)
      throw new WebDavError(`DELETE ${path} failed: HTTP ${res.status}`);
  }

  /** List entries under `prefix` (depth 1). Returns full hrefs (decoded). */
  async list(prefix: string): Promise<string[]> {
    const res = await davFetch(this.opts, prefix, {
      method: "PROPFIND",
      headers: { Depth: "1", "Content-Type": "application/xml" },
      body: '<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>',
    });
    if (!res.ok && res.status !== 207)
      throw new WebDavError(`PROPFIND ${prefix} failed: HTTP ${res.status}`);
    const xml = await res.text();
    const out: string[] = [];
    // per-response split; collections conventionally end with "/"
    const responses = xml.split(/<[^>]*response[\s>]/i).slice(1);
    for (const r of responses) {
      for (const h of hrefs(r)) out.push(isCollection(r) && !h.endsWith("/") ? h + "/" : h);
    }
    return out;
  }
}