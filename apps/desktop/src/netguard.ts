/** Dependency-free network guards (SEC-02): importable from unit tests
 *  without pulling electron into the module graph. */

export const DAV_METHODS = new Set(["PROPFIND", "MKCOL", "PUT", "GET", "DELETE", "OPTIONS", "HEAD"]);

/** SEC-02 (round 2): origin equality via URL parsing — a startsWith() check
 *  would let `http://localhost:5174.evil.com` or `:51749` through. */
export function isSameOrigin(candidateUrl: string, allowedOrigin: string): boolean {
  try { return new URL(candidateUrl).origin === allowedOrigin; } catch { return false; }
}

/** SEC-02: dav-fetch surface — http(s) + WebDAV methods only. Returns an
 *  error message, or null when the request is allowed. */
export function validateDavFetchRequest(req: { url: string; method: string }): string | null {
  let u: URL;
  try { u = new URL(req.url); } catch { return "dav-fetch: invalid url"; }
  if (u.protocol !== "http:" && u.protocol !== "https:") return "dav-fetch: http(s) urls only";
  const method = req.method.toUpperCase();
  if (!DAV_METHODS.has(method)) return `dav-fetch: method ${method} not allowed`;
  return null;
}