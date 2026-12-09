/**
 * Google Drive storage provider (DESIGN.md §5.1 backend 4). DOM-free REST
 * calls over fetch; the OAuth token is acquired by the app shell (implicit
 * flow popup — see lib/storages.ts) and injected here. Scope: drive.file
 * (only files this app creates — privacy-friendly, no full-drive access).
 *
 * Real use requires a Google OAuth client ID configured in the UI; without
 * one the app shows the provider as "not configured" (honest gating).
 */

export class DriveError extends Error {}

/** SEC-05: Drive query-string escaping — backslash first, then quote. */
export function escapeDriveQuote(s: string): string {
  return s.replace(/\\/g, "\\\\").replace(/'/g, "\\'");
}

const DRIVE_API = "https://www.googleapis.com/drive/v3";
/** BUG-02: multipart uploads live on the /upload host, not /drive. */
const DRIVE_UPLOAD_API = "https://www.googleapis.com/upload/drive/v3";
export const DRIVE_SCOPE = "https://www.googleapis.com/auth/drive.file";

/** Build the OAuth 2.0 implicit-flow auth URL (SPA: no client secret).
 *  SEC-05: `state` is a CSRF nonce the caller generated + stored. */
export function buildDriveAuthUrl(
  clientId: string, redirectUri: string, scope = DRIVE_SCOPE, state?: string,
): string {
  const u = new URL("https://accounts.google.com/o/oauth2/v2/auth");
  u.searchParams.set("client_id", clientId);
  u.searchParams.set("redirect_uri", redirectUri);
  u.searchParams.set("response_type", "token");
  u.searchParams.set("scope", scope);
  u.searchParams.set("prompt", "consent");
  if (state) u.searchParams.set("state", state);
  return u.toString();
}

/** Constant-time string equality (no early exit on first differing char). */
export function constantTimeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

/** Extract {access_token, expires_in} from a redirect fragment (#access_token=...).
 *  SEC-05: when `expectedState` is given, the returned fragment's `state`
 *  parameter must constant-time match it or the token is rejected (CSRF). */
export function parseDriveTokenFromHash(
  hash: string, expectedState?: string,
): { accessToken: string; expiresIn: number } | null {
  const h = hash.startsWith("#") ? hash.slice(1) : hash;
  const params = new URLSearchParams(h);
  const token = params.get("access_token");
  if (!token) return null;
  if (expectedState !== undefined &&
      !constantTimeEqual(params.get("state") ?? "", expectedState)) return null;
  return { accessToken: token, expiresIn: Number(params.get("expires_in") ?? 3600) };
}

export class GoogleDriveClient {
  constructor(private token: string) {}

  private async req(path: string, init: RequestInit = {}): Promise<Response> {
    // BUG-02: absolute paths (upload endpoint) bypass the drive-v3 prefix
    const url = path.startsWith("http") ? path : `${DRIVE_API}${path}`;
    const res = await fetch(url, {
      ...init,
      headers: {
        Authorization: `Bearer ${this.token}`,
        ...(init.headers as Record<string, string> | undefined),
      },
    });
    if (res.status === 401 || res.status === 403)
      throw new DriveError(`Google Drive authentication failed (HTTP ${res.status}) — reconnect`);
    return res;
  }

  /** Test connectivity + account: GET /about?fields=user (BUG-02: the
   *  previous /about/user path does not exist in Drive v3 and 404s). */
  async test(): Promise<string> {
    const res = await this.req("/about?fields=user");
    if (!res.ok) throw new DriveError(`Drive test failed: HTTP ${res.status}`);
    const j = (await res.json()) as { user?: { emailAddress?: string } };
    return j.user?.emailAddress ? `Google Drive (${j.user.emailAddress})` : "Google Drive";
  }

  /** Find-or-create a top-level folder by name; returns its id. */
  async ensureFolder(name: string): Promise<string> {
    // SEC-05: escape backslashes BEFORE quotes so "foo\" stays well-formed
    const q = encodeURIComponent(
      `name='${escapeDriveQuote(name)}' and mimeType='application/vnd.google-apps.folder' and trashed=false`);
    const found = await this.req(`/files?q=${q}&fields=files(id,name)&pageSize=1`);
    if (!found.ok) throw new DriveError(`folder lookup failed: HTTP ${found.status}`);
    const fj = (await found.json()) as { files?: { id: string }[] };
    if (fj.files?.length) return fj.files[0].id;
    const created = await this.req("/files?fields=id", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ name, mimeType: "application/vnd.google-apps.folder" }),
    });
    if (!created.ok) throw new DriveError(`folder create failed: HTTP ${created.status}`);
    const cj = (await created.json()) as { id: string };
    return cj.id;
  }

  /** Multipart upload into `folderId`. Returns the file id. */
  async uploadFile(name: string, bytes: Uint8Array, mime: string, folderId: string): Promise<string> {
    const boundary = `gpen${Date.now().toString(36)}`;
    const meta = JSON.stringify({ name, parents: [folderId] });
    // build manually: --boundary\r\nmeta\r\n--boundary\r\n<bytes>\r\n--boundary--
    const enc = new TextEncoder();
    const parts = [
      enc.encode(`--${boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${meta}\r\n`),
      enc.encode(`--${boundary}\r\nContent-Type: ${mime}\r\nContent-Transfer-Encoding: binary\r\n\r\n`),
      bytes,
      enc.encode(`\r\n--${boundary}--`),
    ];
    let total = 0;
    for (const p of parts) total += p.length;
    const out = new Uint8Array(total);
    let off = 0;
    for (const p of parts) { out.set(p, off); off += p.length; }
    const res = await this.req(`${DRIVE_UPLOAD_API}/files?uploadType=multipart&fields=id`, {
      method: "POST",
      headers: { "Content-Type": `multipart/related; boundary=${boundary}` },
      body: out.slice().buffer as ArrayBuffer,
    });
    if (!res.ok) throw new DriveError(`upload failed: HTTP ${res.status}`);
    const j = (await res.json()) as { id: string };
    return j.id;
  }

  async downloadFile(fileId: string): Promise<Uint8Array> {
    const res = await this.req(`/files/${encodeURIComponent(fileId)}?alt=media`);
    if (!res.ok) throw new DriveError(`download failed: HTTP ${res.status}`);
    return new Uint8Array(await res.arrayBuffer());
  }

  async listFiles(folderId: string): Promise<{ id: string; name: string }[]> {
    // SEC-05: folder ids go through the same escaping as folder names
    const q = encodeURIComponent(`'${escapeDriveQuote(folderId)}' in parents and trashed=false`);
    const res = await this.req(`/files?q=${q}&fields=files(id,name)&pageSize=200`);
    if (!res.ok) throw new DriveError(`list failed: HTTP ${res.status}`);
    const j = (await res.json()) as { files?: { id: string; name: string }[] };
    return j.files ?? [];
  }
}