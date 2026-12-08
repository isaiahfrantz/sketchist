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
  /**
   * Optional transport override (desktop main-process proxy: browser fetch is
   * CORS-bound, Node/main fetch is not). Receives the fully-built URL and the
   * request; returns status + raw bytes.
   */
  transport?: (url: string, req: {
    method: string; headers: Record<string, string>; body?: Uint8Array;
  }) => Promise<{ status: number; bytes: Uint8Array }>;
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

function toBytes(body: Uint8Array | string | undefined): Uint8Array | undefined {
  if (body === undefined) return undefined;
  return typeof body === "string" ? new TextEncoder().encode(body) : body;
}

/**
 * Actionable message for a failed fetch. In a browser the overwhelmingly common
 * cause is the WebDAV server refusing the CORS preflight (PROPFIND/PUT +
 * Authorization are not simple requests), so the message says exactly that and
 * points at the fix instead of the opaque "Failed to fetch".
 */
export function describeFetchFailure(baseUrl: string, e: unknown): string {
  const msg = (e as Error)?.message ?? String(e);
  const browser = typeof window !== "undefined";
  const hints = browser
    ? " — in a browser this is usually the server refusing cross-origin access (CORS): WebDAV must answer the OPTIONS preflight with Access-Control-Allow-Origin plus Allow-Methods (PROPFIND, PUT, MKCOL, DELETE, OPTIONS) and Allow-Headers (Authorization, Depth, Content-Type). Server snippets: Storage → WebDAV. Other causes: server unreachable, http:// from an https page (mixed content), untrusted TLS certificate."
    : " — check the server URL, that the server is reachable, and that its TLS certificate is trusted.";
  return `cannot reach ${baseUrl} (${msg})${hints}`;
}

async function davRequest(opts: WebDavOptions, path: string, init: {
  method: string; headers?: Record<string, string>; body?: Uint8Array | string;
}): Promise<{ status: number; bytes: Uint8Array }> {
  const url = davUrl(opts.baseUrl, path);
  const headers = { ...authHeader(opts), ...(init.headers ?? {}) };
  const body = toBytes(init.body);
  if (opts.transport) {
    const r = await opts.transport(url, { method: init.method, headers, body });
    return { status: r.status, bytes: r.bytes };
  }
  let res: Response;
  try {
    res = await fetch(url, { method: init.method, headers, body: body as BodyInit | undefined });
  } catch (e) {
    throw new WebDavError(describeFetchFailure(opts.baseUrl, e));
  }
  return { status: res.status, bytes: new Uint8Array(await res.arrayBuffer()) };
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
    const { status, bytes } = await davRequest(this.opts, "", {
      method: "PROPFIND",
      headers: { Depth: "0", "Content-Type": "application/xml" },
      body: '<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:displayname/></d:prop></d:propfind>',
    });
    if (status === 401 || status === 403)
      throw new WebDavError(`authentication failed (HTTP ${status})`);
    if (status !== 207 && (status < 200 || status >= 300))
      throw new WebDavError(`unexpected HTTP ${status}`);
    const xml = new TextDecoder().decode(bytes);
    const m = /<[^>]*displayname[^>]*>([^<]*)</i.exec(xml);
    return m ? xmlDecode(m[1]) || "WebDAV server" : "WebDAV server";
  }

  /** Create a directory (and parents). Tolerates "already exists". */
  async mkdirp(dir: string): Promise<void> {
    const parts = dir.replace(/^\/+|\/+$/g, "").split("/").filter(Boolean);
    let cur = "";
    for (const part of parts) {
      cur = cur ? `${cur}/${part}` : part;
      const { status } = await davRequest(this.opts, cur + "/", { method: "MKCOL" });
      // 201 created; 405 = method not allowed => already exists (fine)
      if (status !== 201 && status !== 405 && (status < 200 || status >= 300))
        throw new WebDavError(`MKCOL ${cur} failed: HTTP ${status}`);
    }
  }

  async write(path: string, bytes: Uint8Array): Promise<void> {
    const { status } = await davRequest(this.opts, path, {
      method: "PUT",
      headers: { "Content-Type": "application/octet-stream" },
      body: bytes,
    });
    if (status !== 201 && status !== 204 && (status < 200 || status >= 300))
      throw new WebDavError(`PUT ${path} failed: HTTP ${status}`);
  }

  async read(path: string): Promise<Uint8Array | null> {
    const { status, bytes } = await davRequest(this.opts, path, { method: "GET" });
    if (status === 404) return null;
    if (status < 200 || status >= 300) throw new WebDavError(`GET ${path} failed: HTTP ${status}`);
    return bytes;
  }

  async remove(path: string): Promise<void> {
    const { status } = await davRequest(this.opts, path, { method: "DELETE" });
    if (status !== 204 && status !== 404 && (status < 200 || status >= 300))
      throw new WebDavError(`DELETE ${path} failed: HTTP ${status}`);
  }

  /** List entries under `prefix` (depth 1). Returns full hrefs (decoded). */
  async list(prefix: string): Promise<string[]> {
    const { status, bytes } = await davRequest(this.opts, prefix, {
      method: "PROPFIND",
      headers: { Depth: "1", "Content-Type": "application/xml" },
      body: '<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>',
    });
    if (status !== 207 && (status < 200 || status >= 300))
      throw new WebDavError(`PROPFIND ${prefix} failed: HTTP ${status}`);
    const xml = new TextDecoder().decode(bytes);
    const out: string[] = [];
    // per-response split; collections conventionally end with "/"
    const responses = xml.split(/<[^>]*response[\s>]/i).slice(1);
    for (const r of responses) {
      for (const h of hrefs(r)) out.push(isCollection(r) && !h.endsWith("/") ? h + "/" : h);
    }
    return out;
  }
}