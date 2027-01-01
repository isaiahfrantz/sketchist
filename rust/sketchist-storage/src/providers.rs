//! sketchist-storage `providers` — remote storage backends + sync (M7b).
//!
//! The book library writes through a `LocalFsStore`; providers mirror that
//! tree to a remote surface (WebDAV / Google Drive) so books follow the user
//! across devices. iCloud is capability-probed (native-shell only, rule 5 in
//! AGENTS.md): it reports unavailable outside iOS instead of silently lying.
//!
//! Transport is injectable (`Transport` trait) so every provider is unit
//! testable against a fake map transport; production uses `LiveTransport`
//! (reqwest blocking, pure-Rust TLS — no openssl headers for the container).

use std::str::FromStr;

use serde::{Deserialize, Serialize};

/// One HTTP exchange. Kept dumb on purpose: providers own URL/body building.
#[derive(Clone, Debug, PartialEq)]
pub struct HttpRequest {
    pub method: String,
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct HttpResponse {
    pub status: u16,
    pub body: Vec<u8>,
}

/// Injectable HTTP seam (fake in tests, reqwest in production).
pub trait Transport: Send + Sync {
    fn send(&self, req: &HttpRequest) -> Result<HttpResponse, String>;
}

/// SEC-R3-03 / PERF-R3-01: hard connect/read timeouts and a response cap so
/// a hung or malicious endpoint cannot freeze the FFI thread or OOM us.
pub const MAX_HTTP_RESPONSE_BYTES: usize = 64 * 1024 * 1024;

fn http_client() -> &'static reqwest::blocking::Client {
    static CLIENT: std::sync::OnceLock<reqwest::blocking::Client> =
        std::sync::OnceLock::new();
    CLIENT.get_or_init(|| {
        reqwest::blocking::Client::builder()
            .connect_timeout(std::time::Duration::from_secs(8))
            .timeout(std::time::Duration::from_secs(30))
            // Do not silently convert PROPFIND/PUT into GET or strip Auth on
            // redirects; surface 3xx with its Location header instead.
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .expect("reqwest client build")
    })
}

/// True in debug builds or when the user opts into HTTP diagnostics via
/// `SKETCHIST_DEBUG_REMOTE=1` (or legacy `GPEN_DEBUG_REMOTE=1`); production
/// release builds stay silent by default.
pub fn remote_debug_enabled() -> bool {
    static ENABLED: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *ENABLED.get_or_init(|| {
        let env_on = |k: &str| {
            matches!(
                std::env::var(k).as_deref(),
                Ok("1" | "true" | "TRUE" | "yes" | "YES")
            )
        };
        cfg!(debug_assertions)
            || env_on("SKETCHIST_DEBUG_REMOTE")
            || env_on("GPEN_DEBUG_REMOTE")
    })
}

/// Production transport: one shared blocking reqwest client (rustls TLS).
pub struct LiveTransport;

impl Transport for LiveTransport {
    fn send(&self, req: &HttpRequest) -> Result<HttpResponse, String> {
        let debug = remote_debug_enabled();
        let started = debug.then(std::time::Instant::now);
        let client = http_client();
        let mut builder = client
            .request(
                reqwest::Method::from_str(&req.method)
                    .map_err(|e| format!("bad method: {e}"))?,
                &req.url,
            )
            .body(req.body.clone());
        for (k, v) in &req.headers {
            builder = builder.header(k.clone(), v.clone());
        }
        let mut resp = match builder.send() {
            Ok(r) => r,
            Err(e) => {
                if let Some(t0) = started {
                    let ms = t0.elapsed().as_millis();
                    eprintln!("[sketchist-remote] {} {} -> ERROR ({ms}ms): {e}", req.method, req.url);
                }
                return Err(format!("http: {e}"));
            }
        };
        let status = resp.status().as_u16();
        if (300..400).contains(&status) {
            let loc = resp
                .headers()
                .get(reqwest::header::LOCATION)
                .and_then(|v| v.to_str().ok())
                .unwrap_or("(no Location header)");
            if let Some(t0) = started {
                let ms = t0.elapsed().as_millis();
                eprintln!(
                    "[sketchist-remote] {} {} -> HTTP {status} redirect to {loc} ({ms}ms)",
                    req.method, req.url
                );
            }
            return Err(format!(
                "Server redirected (HTTP {status}) to {loc} — update the endpoint URL"
            ));
        }
        let mut body: Vec<u8> = Vec::new();
        struct Capped<'a> {
            buf: &'a mut Vec<u8>,
        }
        impl std::io::Write for Capped<'_> {
            fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
                if self.buf.len() + buf.len() > MAX_HTTP_RESPONSE_BYTES {
                    return Err(std::io::Error::new(
                        std::io::ErrorKind::InvalidInput,
                        "response body exceeds the cap",
                    ));
                }
                self.buf.extend_from_slice(buf);
                Ok(buf.len())
            }
            fn flush(&mut self) -> std::io::Result<()> {
                Ok(())
            }
        }
        resp.copy_to(&mut Capped { buf: &mut body })
            .map_err(|e| format!("body: {e}"))?;
        if let Some(t0) = started {
            let ms = t0.elapsed().as_millis();
            if (200..300).contains(&status) {
                eprintln!(
                    "[sketchist-remote] {} {} -> HTTP {status} ({ms}ms, {}B)",
                    req.method,
                    req.url,
                    body.len()
                );
            } else {
                let snip = body_snippet(&body);
                eprintln!(
                    "[sketchist-remote] {} {} -> HTTP {status} ({ms}ms, {}B){}{}",
                    req.method,
                    req.url,
                    body.len(),
                    if snip.is_empty() { "" } else { " | " },
                    snip
                );
            }
        }
        Ok(HttpResponse { status, body })
    }
}

/// Storage backends offered in the UI. `Local` is the on-disk library itself.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ProviderKind {
    Local,
    #[serde(alias = "webdav")]
    WebDav,
    #[serde(alias = "gdrive")]
    GoogleDrive,
    #[serde(alias = "icloud")]
    ICloud,
    /// SFTP endpoint — pure-Rust `russh` transport, password auth. The
    /// endpoint URL carries `host[:port][/path]`; `user`/`pass` the
    /// credentials.
    #[serde(alias = "sftp")]
    Sftp,
}

impl ProviderKind {
    pub fn label(self) -> &'static str {
        match self {
            ProviderKind::Local => "Local folder",
            ProviderKind::WebDav => "WebDAV",
            ProviderKind::GoogleDrive => "Google Drive",
            ProviderKind::ICloud => "iCloud Drive",
            ProviderKind::Sftp => "SFTP",
        }
    }
}

/// Parse an SFTP endpoint URL into `(host, port, base_path)`. Accepts
/// `sftp://host[:port][/path]`, `ssh://…`, or a bare `host[:port][/path]`;
/// any `user@` in the URL is ignored (the credentials fields win). Default
/// port 22; the base path defaults to `/` (every sync path stays under it).
pub fn normalize_sftp_url(raw: &str) -> Option<(String, u16, String)> {
    let s = raw.trim();
    if s.is_empty() {
        return None;
    }
    let rest = s
        .strip_prefix("sftp://")
        .or_else(|| s.strip_prefix("ssh://"))
        .unwrap_or(s);
    let (authority, path) = match rest.find('/') {
        Some(i) => (&rest[..i], &rest[i + 1..]),
        None => (rest, ""),
    };
    let authority = authority.rsplit('@').next().unwrap_or(authority);
    let (host, port) = match authority.rsplit_once(':') {
        Some((h, p)) => (h.to_string(), p.parse::<u16>().ok()?),
        None => (authority.to_string(), 22),
    };
    if host.is_empty() {
        return None;
    }
    Some((host, port, format!("/{}", path.trim_matches('/'))))
}

/// Normalize `dav://` → `http://` and `davs://` → `https://` so standard Linux/
/// macOS file-manager WebDAV URIs work cleanly with reqwest.
pub fn normalize_webdav_url(raw: &str) -> String {
    let trimmed = raw.trim();
    let lower = trimmed.to_ascii_lowercase();
    if lower.starts_with("davs://") {
        format!("https://{}", &trimmed[7..])
    } else if lower.starts_with("dav://") {
        format!("http://{}", &trimmed[6..])
    } else {
        trimmed.to_string()
    }
}

/// Validate a provider-relative path before it reaches a remote transport.
/// Empty paths are allowed for listing the configured root; manifest callers
/// additionally reject empty file names. Percent-encoded separators and URL
/// query/fragment markers are rejected because their interpretation differs
/// between SFTP and WebDAV servers.
pub(crate) fn safe_remote_path(path: &str) -> bool {
    if path.starts_with('/')
        || path.contains('\\')
        || path.contains('\0')
        || path.contains('%')
        || path.contains('?')
        || path.contains('#')
        || path.contains("//")
    {
        return false;
    }
    let trimmed = path.trim_end_matches('/');
    if trimmed.is_empty() {
        return path.is_empty();
    }
    trimmed
        .split('/')
        .all(|part| !part.is_empty() && part != "." && part != "..")
}

const MAX_SFTP_READ_BYTES: u64 = 64 * 1024 * 1024;
const MAX_SFTP_LIST_ENTRIES: usize = 100_000;
const MAX_SFTP_LIST_DEPTH: usize = 16;

/// True only for literal loopback/private/link-local addresses or localhost.
/// Hostname suffixes such as `.local` are not proof of a private network.
fn is_local_or_lan_host(host: &str) -> bool {
    let h = host.trim_matches(['[', ']']).to_ascii_lowercase();
    if matches!(h.as_str(), "localhost" | "127.0.0.1" | "::1") {
        return true;
    }
    if let Ok(ip) = h.parse::<std::net::Ipv4Addr>() {
        return ip.is_loopback() || ip.is_private() || ip.is_link_local();
    }
    if let Ok(ip) = h.parse::<std::net::Ipv6Addr>() {
        return ip.is_loopback() || (ip.segments()[0] & 0xfe00) == 0xfc00;
    }
    false
}

/// Per-endpoint connection settings, persisted as JSON next to the config.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct ProviderConfig {
    /// Unique endpoint identifier (e.g. `"webdav-home-nas"`). Empty on legacy
    /// single-endpoint configs; filled on load/configure.
    #[serde(default)]
    pub id: String,
    /// User-chosen unique display name (e.g. `"Home NAS"`).
    #[serde(default)]
    pub name: String,
    pub kind: ProviderKind,
    /// WebDAV base URL (e.g. `https://nas.example/dav/gpen` or `dav://192.168.1.203:30035`).
    pub url: String,
    pub user: String,
    pub pass: String,
    /// Google Drive OAuth access token (full consent flow deferred).
    pub token: String,
    /// Google Drive folder id to sync into.
    pub folder: String,
}

impl std::fmt::Debug for ProviderConfig {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ProviderConfig")
            .field("id", &self.id)
            .field("name", &self.name)
            .field("kind", &self.kind)
            .field("url", &self.sanitized_url())
            .field("user", &self.user)
            .field("pass", &if self.pass.is_empty() { "" } else { "<redacted>" })
            .field("token", &if self.token.is_empty() { "" } else { "<redacted>" })
            .field("folder", &self.folder)
            .finish()
    }
}

impl ProviderConfig {
    pub fn blank(kind: ProviderKind) -> Self {
        Self {
            id: String::new(),
            name: String::new(),
            kind,
            url: String::new(),
            user: String::new(),
            pass: String::new(),
            token: String::new(),
            folder: String::new(),
        }
    }

    /// URL suitable for display/logging without embedded userinfo.
    pub fn sanitized_url(&self) -> String {
        let Some((scheme, rest)) = self.url.split_once("://") else {
            return self.url.clone();
        };
        let authority_end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
        let (authority, suffix) = rest.split_at(authority_end);
        let Some((_, host)) = authority.rsplit_once('@') else {
            return self.url.clone();
        };
        format!("{scheme}://{host}{suffix}")
    }

    /// Validation gate before a config can be persisted/used.
    pub fn validate(&self) -> Result<(), String> {
        let has_url_userinfo = self.url.split_once("://").is_some_and(|(_, rest)| {
            rest.split(['/', '?', '#'])
                .next()
                .unwrap_or("")
                .contains('@')
        });
        if has_url_userinfo || (self.kind == ProviderKind::Sftp && self.url.contains('@')) {
            return Err("credentials must not be embedded in the provider URL".into());
        }
        match self.kind {
            ProviderKind::Local => Ok(()),
            ProviderKind::Sftp => {
                if normalize_sftp_url(&self.url).is_none() {
                    return Err(
                        "SFTP needs a host URL (e.g. sftp://nas.example:22/books)".into(),
                    );
                }
                Ok(())
            }
            ProviderKind::WebDav => {
                let normalized = normalize_webdav_url(&self.url);
                if normalized.is_empty() {
                    return Err("WebDAV needs a URL".into());
                }
                // SEC-R3-03: https/davs everywhere on the public internet;
                // http/dav permitted on loopback and private LAN hosts (e.g. NAS).
                let lower = normalized.to_ascii_lowercase();
                let rest = if let Some(r) = lower.strip_prefix("https://") {
                    r
                } else if let Some(r) = lower.strip_prefix("http://") {
                    let authority = r.split(['/', '?', '#']).next().unwrap_or("");
                    let hostport = authority.rsplit('@').next().unwrap_or(authority);
                    let host = if hostport.starts_with('[') {
                        hostport.split(']').next().unwrap_or(hostport)
                    } else {
                        hostport.split(':').next().unwrap_or(hostport)
                    };
                    if !is_local_or_lan_host(host) {
                        return Err(
                            "WebDAV needs https:// or davs:// (http/dav allowed on loopback/LAN only)"
                                .into(),
                        );
                    }
                    r
                } else {
                    return Err("WebDAV URL needs an http(s):// or dav(s):// scheme".into());
                };
                if rest.is_empty() {
                    return Err("WebDAV URL needs a host".into());
                }
                Ok(())
            }
            ProviderKind::GoogleDrive => {
                if self.token.trim().is_empty() {
                    return Err("Google Drive needs an access token".into());
                }
                // SEC-R3-03: the folder id feeds a Drive `q` filter; keep the
                // charset strict so nothing can be injected into the query.
                if !self.folder.is_empty()
                    && !self
                        .folder
                        .chars()
                        .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
                {
                    return Err("Google Drive folder id is invalid".into());
                }
                Ok(())
            }
            ProviderKind::ICloud => Ok(()),
        }
    }
}

/// Remote byte surface keyed by store-relative path (same contract as
/// `PageStore`), plus a capability probe for rule-5 fallbacks and a real
/// connectivity/auth check.
pub trait RemoteStore {
    fn kind(&self) -> ProviderKind;
    fn available(&self) -> bool;
    fn read(&mut self, path: &str) -> Option<Vec<u8>>;
    fn write(&mut self, path: &str, bytes: &[u8]) -> Result<(), String>;
    fn remove(&mut self, path: &str);
    /// Recursive relative paths under `prefix` (empty prefix = everything).
    fn list(&mut self, prefix: &str) -> Vec<String>;
    /// Scoped listing used by `sync_two_way`: on shared WebDAV roots with an
    /// empty prefix, only walks Sketchist's own top-level folders so unrelated
    /// NAS directories are never crawled or pulled.
    fn list_for_sync(&mut self, prefix: &str) -> Vec<String> {
        self.list(prefix)
    }
    /// Ensure a remote directory/collection exists (e.g. `.books`).
    fn ensure_dir(&mut self, _dir: &str) -> Result<(), String> {
        if self.available() {
            Ok(())
        } else {
            Err(format!("{} provider unavailable", self.kind().label()))
        }
    }
    /// Immediate children of `dir`: `(child_name, is_dir)`. Default derives
    /// immediate children from `list(dir)` for flat-key stores (Drive / fakes).
    fn list_dir(&mut self, dir: &str) -> Vec<(String, bool)> {
        let pre = dir.trim_matches('/');
        let mut seen: std::collections::BTreeMap<String, bool> =
            std::collections::BTreeMap::new();
        for full in self.list(pre) {
            let rel = if pre.is_empty() {
                full.as_str()
            } else if let Some(rest) = full.strip_prefix(&format!("{pre}/")) {
                rest
            } else {
                continue;
            };
            if rel.is_empty() {
                continue;
            }
            if let Some((first, _)) = rel.split_once('/') {
                seen.insert(first.to_string(), true);
            } else {
                seen.entry(rel.to_string()).or_insert(false);
            }
        }
        seen.into_iter().collect()
    }
    /// Remove an empty/remote directory collection if the backend uses real dirs.
    fn remove_dir(&mut self, _dir: &str) {}
    /// Probe reachability and credentials against the remote server.
    fn test_connection(&mut self) -> Result<String, String> {
        if self.available() {
            Ok("Connected".into())
        } else {
            Err(format!("{} provider unavailable", self.kind().label()))
        }
    }
    /// Full setup test (reachability + credentials + write permission).
    fn test_write_access(&mut self) -> Result<String, String> {
        self.test_connection()
    }
    /// Drain recent HTTP debug trace lines (never includes credentials).
    fn take_trace(&mut self) -> Vec<String> {
        Vec::new()
    }
}

/// Top-level directories belonging to a Sketchist library.
const GPEN_SYNC_ROOTS: &[&str] = &[
    "library",
    "books",
    "docs",
    "exports",
    "templates",
    "cell-templates",
    "stamps",
];
fn basic_auth(user: &str, pass: &str) -> String {
    const T: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut raw = Vec::with_capacity(user.len() + 1 + pass.len());
    raw.extend_from_slice(user.as_bytes());
    raw.push(b':');
    raw.extend_from_slice(pass.as_bytes());
    let mut out = String::with_capacity(raw.len().div_ceil(3) * 4);
    for chunk in raw.chunks(3) {
        let b = [
            chunk[0],
            chunk.get(1).copied().unwrap_or(0),
            chunk.get(2).copied().unwrap_or(0),
        ];
        let n = ((b[0] as u32) << 16) | ((b[1] as u32) << 8) | b[2] as u32;
        out.push(T[((n >> 18) & 63) as usize] as char);
        out.push(T[((n >> 12) & 63) as usize] as char);
        out.push(if chunk.len() > 1 {
            T[((n >> 6) & 63) as usize] as char
        } else {
            '='
        });
        out.push(if chunk.len() > 2 {
            T[(n & 63) as usize] as char
        } else {
            '='
        });
    }
    out
}

/// Percent-decode a PROPFIND href (`%20` etc.) back to a path.
fn href_decode(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' && i + 2 < b.len() {
            let hex = std::str::from_utf8(&b[i + 1..i + 3]).unwrap_or("");
            if let Ok(v) = u8::from_str_radix(hex, 16) {
                out.push(v);
                i += 3;
                continue;
            }
        }
        out.push(b[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// BUG-R3-02: case- and prefix-insensitive href extraction from a PROPFIND
/// multistatus body (real servers emit `<d:href>`, `<D:href>`, `<href>`...).
fn href_values(xml: &str) -> Vec<String> {
    let bytes = xml.as_bytes();
    let mut out = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] != b'<' {
            i += 1;
            continue;
        }
        let Some(close) = bytes[i..].iter().position(|&b| b == b'>') else { break };
        let tag = &xml[i + 1..i + close];
        i += close + 1;
        if tag.starts_with('/')
            || tag.starts_with('?')
            || tag.starts_with('!')
        {
            continue;
        }
        let local = tag.to_ascii_lowercase();
        let local = local.split(':').next_back().unwrap_or(&local);
        if local != "href" {
            continue;
        }
        // the value runs until the next tag open
        let Some(next) = bytes[i..].iter().position(|&b| b == b'<') else { break };
        out.push(xml[i..i + next].to_string());
        i += next;
    }
    out
}

/// Parse `<*:response>...</*:response>` blocks from a PROPFIND multistatus XML
/// body, returning `(href, is_collection)`. Detects collections both via
/// trailing `/` and via `<*:collection` inside `<*:resourcetype>` (many WebDAV
/// servers omit trailing `/` on directory hrefs).
fn propfind_entries(xml: &str) -> Vec<(String, bool)> {
    let lower = xml.to_ascii_lowercase();
    let mut out = Vec::new();
    let mut pos = 0;
    while pos < lower.len() {
        let Some(rel_open) = lower[pos..].find('<') else { break };
        let start = pos + rel_open;
        let Some(rel_gt) = lower[start..].find('>') else { break };
        let tag = &lower[start + 1..start + rel_gt];
        let tag_name = tag.split_whitespace().next().unwrap_or("");
        let local = tag_name.split(':').next_back().unwrap_or(tag_name);
        pos = start + rel_gt + 1;
        if local != "response" || tag_name.starts_with('/') {
            continue;
        }
        // Find matching closing `</*:response>`
        let mut end = xml.len();
        let mut scan = pos;
        while scan < lower.len() {
            let Some(c_rel) = lower[scan..].find("</") else { break };
            let c_start = scan + c_rel;
            let Some(c_gt) = lower[c_start..].find('>') else { break };
            let close_tag = lower[c_start + 2..c_start + c_gt].trim();
            let close_local = close_tag.split(':').next_back().unwrap_or(close_tag);
            if close_local == "response" {
                end = c_start;
                pos = c_start + c_gt + 1;
                break;
            }
            scan = c_start + c_gt + 1;
        }
        let block = &xml[start..end];
        let block_lower = &lower[start..end];
        let is_coll_tag = block_lower.contains(":collection")
            || block_lower.contains("<collection");
        for href in href_values(block) {
            let is_coll = is_coll_tag || href.ends_with('/');
            out.push((href, is_coll));
        }
    }
    if out.is_empty() {
        for href in href_values(xml) {
            let is_coll = href.ends_with('/');
            out.push((href, is_coll));
        }
    }
    out
}

/// Strip HTML/XML tags and collapse whitespace to extract a short readable
/// error snippet from a non-2xx HTTP body (never logs request credentials).
fn body_snippet(body: &[u8]) -> String {
    if body.is_empty() {
        return String::new();
    }
    let text = String::from_utf8_lossy(body);
    let mut plain = String::with_capacity(text.len().min(200));
    let mut in_tag = false;
    let mut prev_space = true;
    for ch in text.chars() {
        match ch {
            '<' => in_tag = true,
            '>' => {
                in_tag = false;
                if !prev_space {
                    plain.push(' ');
                    prev_space = true;
                }
            }
            c if !in_tag => {
                if c.is_whitespace() {
                    if !prev_space {
                        plain.push(' ');
                        prev_space = true;
                    }
                } else {
                    plain.push(c);
                    prev_space = false;
                    if plain.len() >= 140 {
                        break;
                    }
                }
            }
            _ => {}
        }
    }
    plain.trim().to_string()
}

/// WebDAV: PROPFIND/GET/PUT/DELETE/MKCOL against a base URL.
pub struct WebDavStore {
    base: String,
    auth: String,
    t: Box<dyn Transport>,
    /// PERF-R3-01: parent dirs already MKCOL'd this session (saves 3-4
    /// requests per tile write).
    dirs: std::collections::HashSet<String>,
    /// Recent HTTP debug trace lines (never includes credentials).
    trace: Vec<String>,
}

const MAX_TRACE_LINES: usize = 80;
const PROPFIND_BODY: &[u8] =
    br#"<?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>"#;

impl WebDavStore {
    pub fn new(base: String, user: String, pass: String, t: Box<dyn Transport>) -> Self {
        Self {
            base: normalize_webdav_url(&base).trim_end_matches('/').to_string(),
            // BUG-R3-02: RFC 7617 scheme prefix; bare base64 401s everywhere.
            auth: format!("Basic {}", basic_auth(&user, &pass)),
            t,
            dirs: std::collections::HashSet::new(),
            trace: Vec::new(),
        }
    }

    fn push_trace(&mut self, line: String) {
        if self.trace.len() >= MAX_TRACE_LINES {
            self.trace.remove(0);
        }
        self.trace.push(line);
    }

    fn url(&self, path: &str) -> String {
        let p = path.trim_start_matches('/');
        if p.is_empty() {
            format!("{}/", self.base)
        } else {
            format!("{}/{p}", self.base)
        }
    }

    /// Collection URL with trailing slash so WebDAV servers never 301-redirect
    /// `PROPFIND /dir` or `MKCOL /dir` into `/dir/`.
    fn dir_url(&self, path: &str) -> String {
        let p = path.trim_matches('/');
        if p.is_empty() {
            format!("{}/", self.base)
        } else {
            format!("{}/{p}/", self.base)
        }
    }

    /// BUG-R3-02 + root-URL fix: real servers return path-only (percent-encoded)
    /// hrefs, including against root URLs with no path component like
    /// `http://192.168.1.203:30035`.
    fn strip_base(&self, href: &str) -> String {
        let h = href.trim();
        if let Some(rest) = h.strip_prefix(&self.base) {
            return rest.trim_start_matches('/').to_string();
        }
        if let (Some(bs), Some(hs)) = (self.base.find("://"), h.find("://")) {
            let b_after = &self.base[bs + 3..];
            let h_after = &h[hs + 3..];
            let (b_auth, b_path) = match b_after.find('/') {
                Some(i) => (&b_after[..i], &b_after[i..]),
                None => (b_after, ""),
            };
            let (h_auth, h_path) = match h_after.find('/') {
                Some(i) => (&h_after[..i], &h_after[i..]),
                None => (h_after, ""),
            };
            if b_auth.eq_ignore_ascii_case(h_auth) {
                if b_path.is_empty() {
                    return h_path.trim_start_matches('/').to_string();
                }
                if let Some(rest) = h_path.strip_prefix(b_path) {
                    return rest.trim_start_matches('/').to_string();
                }
            }
        }
        if h.starts_with('/') {
            if let Some(scheme_end) = self.base.find("://") {
                let after = &self.base[scheme_end + 3..];
                if let Some(slash) = after.find('/') {
                    let path = &after[slash..];
                    if let Some(rest) = h.strip_prefix(path) {
                        return rest.trim_start_matches('/').to_string();
                    }
                    return String::new();
                }
                // Root URL with no path component (e.g. http://192.168.1.203:30035)
                return h.trim_start_matches('/').to_string();
            }
        }
        String::new()
    }

    fn req_url(
        &mut self,
        method: &str,
        url: String,
        extra: &[(String, String)],
        body: Vec<u8>,
    ) -> Result<HttpResponse, String> {
        let mut headers = vec![("Authorization".to_string(), self.auth.clone())];
        headers.extend_from_slice(extra);
        let debug = remote_debug_enabled();
        let started = debug.then(std::time::Instant::now);
        let res = self.t.send(&HttpRequest {
            method: method.into(),
            url: url.clone(),
            headers,
            body,
        });
        if let Some(t0) = started {
            let ms = t0.elapsed().as_millis();
            match &res {
                Ok(r) => {
                    let extra_msg = if !(200..300).contains(&r.status) {
                        let snip = body_snippet(&r.body);
                        if snip.is_empty() {
                            String::new()
                        } else {
                            format!(" | {snip}")
                        }
                    } else {
                        String::new()
                    };
                    self.push_trace(format!(
                        "{method} {url} -> HTTP {} ({ms}ms, {}B){extra_msg}",
                        r.status,
                        r.body.len()
                    ));
                }
                Err(e) => self.push_trace(format!("{method} {url} -> ERROR ({ms}ms): {e}")),
            }
        }
        res
    }

    fn req(
        &mut self,
        method: &str,
        path: &str,
        extra: &[(String, String)],
        body: Vec<u8>,
    ) -> Result<HttpResponse, String> {
        let url = self.url(path);
        self.req_url(method, url, extra, body)
    }

    /// Check whether a remote collection already exists via `PROPFIND Depth: 0`.
    fn dir_exists(&mut self, dir: &str) -> bool {
        let url = self.dir_url(dir);
        matches!(
            self.req_url(
                "PROPFIND",
                url,
                &[
                    ("Depth".to_string(), "0".to_string()),
                    (
                        "Content-Type".to_string(),
                        "application/xml; charset=utf-8".to_string(),
                    ),
                ],
                PROPFIND_BODY.to_vec(),
            ),
            Ok(r) if (200..300).contains(&r.status)
        )
    }

    /// MKCOL every missing parent dir. Uses RFC 4918 canonical URL (no trailing
    /// slash), tolerates 405 (already exists), checks `PROPFIND` when a server
    /// answers 403 for an existing dir, and fails fast with a clear error when
    /// the path is read-only instead of proceeding to a confusing `PUT -> 409`.
    fn mkdirs(&mut self, path: &str) -> Result<(), String> {
        let parts: Vec<&str> = path.split('/').collect();
        let mut cur = String::new();
        for p in &parts[..parts.len().saturating_sub(1)] {
            if cur.is_empty() {
                cur = p.to_string();
            } else {
                cur.push('/');
                cur.push_str(p);
            }
            if self.dirs.contains(&cur) {
                continue;
            }
            // RFC 4918 §9.3: canonical MKCOL target has no trailing slash.
            let url = self.url(&cur);
            let dir_with_slash = self.dir_url(&cur);
            let resp = match self.req_url("MKCOL", url, &[], Vec::new()) {
                Ok(r) => r,
                Err(e) => {
                    // Apache mod_dav / mod_dir answers `MKCOL /dir` with
                    // `301 -> /dir/` when `/dir` already exists as a folder.
                    if e.contains(&dir_with_slash) || self.dir_exists(&cur) {
                        self.dirs.insert(cur.clone());
                        continue;
                    }
                    return Err(e);
                }
            };
            match resp.status {
                200..=299 | 405 => {
                    self.dirs.insert(cur.clone());
                }
                401 => {
                    return Err(format!(
                        "Authentication failed (HTTP 401) creating folder '{cur}/'"
                    ));
                }
                403 => {
                    // Some servers return 403 instead of 405 when the folder
                    // already exists; verify before declaring read-only.
                    if self.dir_exists(&cur) {
                        self.dirs.insert(cur.clone());
                    } else {
                        return Err(format!(
                            "Cannot create folder '{cur}/' (HTTP 403) — this WebDAV URL is read-only or lacks write permission. Try appending a writable subfolder/share to the endpoint URL."
                        ));
                    }
                }
                s => {
                    if self.dir_exists(&cur) {
                        self.dirs.insert(cur.clone());
                    } else {
                        return Err(format!(
                            "WebDAV MKCOL '{cur}/' failed (HTTP {s})"
                        ));
                    }
                }
            }
        }
        Ok(())
    }

    fn list_scoped(&mut self, prefix: &str, allowed_roots: Option<&[&str]>) -> Vec<String> {
        const MAX_WEBDAV_LIST_ENTRIES: usize = 100_000;
        const MAX_WEBDAV_LIST_REQUESTS: usize = 2_000;
        // Depth:1 walk, recursed client-side (Depth:infinity is not universal).
        let mut out = Vec::new();
        let start = prefix.trim_matches('/').to_string();
        let mut stack = vec![(start, 0usize)];
        let mut visited: std::collections::HashSet<String> =
            std::collections::HashSet::new();
        let mut requests = 0usize;
        while let Some((dir, depth)) = stack.pop() {
            // BUG-R3-02 loop protection: visited set + depth/request/entry ceilings.
            if depth > 16
                || requests >= MAX_WEBDAV_LIST_REQUESTS
                || out.len() >= MAX_WEBDAV_LIST_ENTRIES
                || !visited.insert(dir.clone())
            {
                continue;
            }
            requests += 1;
            let url = self.dir_url(&dir);
            let Ok(resp) = self.req_url(
                "PROPFIND",
                url,
                &[
                    ("Depth".to_string(), "1".to_string()),
                    (
                        "Content-Type".to_string(),
                        "application/xml; charset=utf-8".to_string(),
                    ),
                ],
                PROPFIND_BODY.to_vec(),
            ) else {
                continue;
            };
            // BUG-R3-02: 207 Multi-Status is success; 401/403/500 bodies must
            // not masquerade as empty directories.
            if !(200..300).contains(&resp.status) {
                continue;
            }
            let xml = String::from_utf8_lossy(&resp.body);
            let own = dir.trim_end_matches('/').to_string();
            for (raw_href, is_coll) in propfind_entries(&xml) {
                let raw = href_decode(&raw_href);
                let rel = self.strip_base(&raw);
                if rel.is_empty() {
                    continue;
                }
                let clean = rel.trim_end_matches('/').to_string();
                if !safe_remote_path(&clean) {
                    continue;
                }
                // the collection's own href (dir or dir/) must not re-push itself
                if !own.is_empty() && clean == own {
                    continue;
                }
                // On shared NAS roots during full sync, only recurse into
                // Sketchist's own top-level directories.
                if depth == 0 && own.is_empty() {
                    if let Some(roots) = allowed_roots {
                        let top = clean.split('/').next().unwrap_or("");
                        if !roots.contains(&top) {
                            continue;
                        }
                    }
                }
                if is_coll || rel.ends_with('/') {
                    stack.push((clean, depth + 1));
                } else {
                    out.push(rel);
                }
            }
        }
        out.sort();
        out.dedup();
        out
    }
}

impl RemoteStore for WebDavStore {
    fn kind(&self) -> ProviderKind {
        ProviderKind::WebDav
    }
    fn available(&self) -> bool {
        !self.base.is_empty()
    }
    fn read(&mut self, path: &str) -> Option<Vec<u8>> {
        if !safe_remote_path(path) {
            return None;
        }
        let Ok(r) = self.req("GET", path, &[], Vec::new()) else {
            return None;
        };
        if (200..300).contains(&r.status) {
            Some(r.body)
        } else {
            None
        }
    }
    fn write(&mut self, path: &str, bytes: &[u8]) -> Result<(), String> {
        if !safe_remote_path(path) {
            return Err(format!("unsafe remote path: {path:?}"));
        }
        self.mkdirs(path)?;
        let r = self.req("PUT", path, &[], bytes.to_vec())?;
        if (200..300).contains(&r.status) {
            Ok(())
        } else if r.status == 401 || r.status == 403 {
            Err(format!("WebDAV auth failed on PUT {path} (HTTP {})", r.status))
        } else {
            Err(format!("WebDAV PUT {path} -> HTTP {}", r.status))
        }
    }
    fn remove(&mut self, path: &str) {
        if !safe_remote_path(path) {
            return;
        }
        let _ = self.req("DELETE", path, &[], Vec::new());
    }
    fn list(&mut self, prefix: &str) -> Vec<String> {
        self.list_scoped(prefix, None)
    }
    fn list_for_sync(&mut self, prefix: &str) -> Vec<String> {
        if prefix.trim_matches('/').is_empty() {
            self.list_scoped("", Some(GPEN_SYNC_ROOTS))
        } else {
            self.list_scoped(prefix, None)
        }
    }
    fn ensure_dir(&mut self, dir: &str) -> Result<(), String> {
        let clean = dir.trim_matches('/');
        if clean.is_empty() {
            return Ok(());
        }
        self.mkdirs(&format!("{clean}/.gpen-dir"))
    }
    fn list_dir(&mut self, dir: &str) -> Vec<(String, bool)> {
        let clean = dir.trim_matches('/');
        let url = self.dir_url(clean);
        let Ok(resp) = self.req_url(
            "PROPFIND",
            url,
            &[
                ("Depth".to_string(), "1".to_string()),
                (
                    "Content-Type".to_string(),
                    "application/xml; charset=utf-8".to_string(),
                ),
            ],
            PROPFIND_BODY.to_vec(),
        ) else {
            return Vec::new();
        };
        if !(200..300).contains(&resp.status) {
            return Vec::new();
        }
        let xml = String::from_utf8_lossy(&resp.body);
        let mut out: std::collections::BTreeMap<String, bool> =
            std::collections::BTreeMap::new();
        for (raw_href, is_coll) in propfind_entries(&xml) {
            let raw = href_decode(&raw_href);
            let rel = self.strip_base(&raw);
            let rel_clean = rel.trim_matches('/');
            if rel_clean.is_empty() || rel_clean == clean {
                continue;
            }
            let child = if clean.is_empty() {
                rel_clean
            } else if let Some(rest) = rel_clean.strip_prefix(&format!("{clean}/")) {
                rest
            } else {
                continue;
            };
            if child.is_empty() || child.contains('/') || !safe_remote_path(child) {
                continue;
            }
            let is_dir = is_coll || rel.ends_with('/');
            out.entry(child.to_string())
                .and_modify(|v| *v |= is_dir)
                .or_insert(is_dir);
        }
        out.into_iter().collect()
    }
    fn remove_dir(&mut self, dir: &str) {
        let clean = dir.trim_matches('/');
        if clean.is_empty() {
            return;
        }
        let url = self.dir_url(clean);
        let _ = self.req_url("DELETE", url, &[], Vec::new());
        self.dirs.remove(clean);
    }
    fn test_connection(&mut self) -> Result<String, String> {
        if self.base.is_empty() {
            return Err("WebDAV needs a URL".into());
        }
        let url = self.dir_url("");
        let resp = self.req_url(
            "PROPFIND",
            url.clone(),
            &[
                ("Depth".to_string(), "0".to_string()),
                (
                    "Content-Type".to_string(),
                    "application/xml; charset=utf-8".to_string(),
                ),
            ],
            PROPFIND_BODY.to_vec(),
        )?;
        match resp.status {
            200..=299 => Ok(format!("Connected (HTTP {})", resp.status)),
            401 | 403 => Err(format!(
                "Authentication failed (HTTP {}) — check username and password",
                resp.status
            )),
            404 => Err(format!(
                "Endpoint path not found (HTTP 404) at {url} — check URL"
            )),
            405 => {
                // Some WebDAV frontends require OPTIONS rather than PROPFIND on root
                let opt = self.req_url("OPTIONS", url, &[], Vec::new())?;
                if (200..300).contains(&opt.status) {
                    Ok(format!("Connected (HTTP {} via OPTIONS)", opt.status))
                } else {
                    Err(format!(
                        "WebDAV PROPFIND/OPTIONS rejected (HTTP {})",
                        opt.status
                    ))
                }
            }
            s => Err(format!("WebDAV server returned HTTP {s}")),
        }
    }
    fn test_write_access(&mut self) -> Result<String, String> {
        if self.base.is_empty() {
            return Err("WebDAV needs a URL".into());
        }
        // Depth:1 probe checks connectivity + auth AND discovers top-level
        // subfolders/shares so we can guide the user if `/` is read-only.
        let url = self.dir_url("");
        let resp = self.req_url(
            "PROPFIND",
            url.clone(),
            &[
                ("Depth".to_string(), "1".to_string()),
                (
                    "Content-Type".to_string(),
                    "application/xml; charset=utf-8".to_string(),
                ),
            ],
            PROPFIND_BODY.to_vec(),
        )?;
        match resp.status {
            200..=299 => {}
            401 | 403 => {
                return Err(format!(
                    "Authentication failed (HTTP {}) — check username and password",
                    resp.status
                ));
            }
            404 => {
                return Err(format!(
                    "Endpoint path not found (HTTP 404) at {url} — check URL"
                ));
            }
            405 => {
                let opt = self.req_url("OPTIONS", url, &[], Vec::new())?;
                if !(200..300).contains(&opt.status) {
                    return Err(format!(
                        "WebDAV PROPFIND/OPTIONS rejected (HTTP {})",
                        opt.status
                    ));
                }
            }
            s => return Err(format!("WebDAV server returned HTTP {s}")),
        }

        // Collect immediate child folders at this URL for actionable guidance.
        let xml = String::from_utf8_lossy(&resp.body);
        let mut folders: Vec<String> = Vec::new();
        for (raw_href, is_coll) in propfind_entries(&xml) {
            if !is_coll {
                continue;
            }
            let raw = href_decode(&raw_href);
            let rel = self.strip_base(&raw);
            let clean = rel.trim_matches('/').to_string();
            if !clean.is_empty() && !clean.contains('/') && !folders.contains(&clean) {
                folders.push(clean);
            }
        }
        folders.sort();

        // Probe actual write permission with a tiny temp file + immediate cleanup.
        const PROBE: &str = ".gpen-write-test";
        let put = self.req("PUT", PROBE, &[], b"ok".to_vec())?;
        if (200..300).contains(&put.status) {
            let _ = self.req("DELETE", PROBE, &[], Vec::new());
            return Ok(format!("Connected & writable (HTTP {})", resp.status));
        }
        if put.status == 401 {
            return Err("Authentication failed on write (HTTP 401)".into());
        }
        if !folders.is_empty() {
            let shown: Vec<&str> = folders.iter().take(6).map(|s| s.as_str()).collect();
            return Err(format!(
                "Connected, but this URL is read-only (HTTP {}). Subfolders found: {} — append a writable folder to your URL (e.g. {}/{})",
                put.status,
                shown.join(", "),
                self.base,
                shown[0]
            ));
        }
        Err(format!(
            "Connected, but this URL is not writable (HTTP {}) — check WebDAV folder permissions or append a writable subfolder to the URL",
            put.status
        ))
    }
    fn take_trace(&mut self) -> Vec<String> {
        std::mem::take(&mut self.trace)
    }
}

/// Google Drive v3: flat file names encode store paths ('/' -> '~'); a token
/// from the Dart-side OAuth flow authorizes. The full consent dance is
/// deferred (documented limitation); sync works with any valid access token.
pub struct DriveStore {
    token: String,
    folder: String,
    t: Box<dyn Transport>,
    /// PERF-R3-01: name->id listing cached across a sync session (sync used
    /// to re-fetch the whole folder listing for every single file op).
    cache: Option<Vec<(String, String)>>,
    trace: Vec<String>,
}

impl DriveStore {
    pub fn new(token: String, folder: String, t: Box<dyn Transport>) -> Self {
        Self {
            token,
            folder,
            t,
            cache: None,
            trace: Vec::new(),
        }
    }

    fn push_trace(&mut self, line: String) {
        if self.trace.len() >= MAX_TRACE_LINES {
            self.trace.remove(0);
        }
        self.trace.push(line);
    }

    /// BUG-R3-06: an empty folder id means the Drive app root, not `''`
    /// (which the API rejects with 400/404).
    fn folder_or_root(&self) -> &str {
        if self.folder.trim().is_empty() {
            "root"
        } else {
            &self.folder
        }
    }

    /// BUG-R3-06: injective path<->name encoding. Escape '~' first so a
    /// literal tilde in a filename cannot collide with the '/' separator.
    fn encode(path: &str) -> String {
        path.replace('~', "%7E").replace('/', "~")
    }
    fn decode(name: &str) -> String {
        name.replace('~', "/").replace("%7E", "~")
    }

    fn send_res(
        &mut self,
        method: &str,
        url: &str,
        body: Vec<u8>,
        ctype: &str,
    ) -> Result<HttpResponse, String> {
        let debug = remote_debug_enabled();
        let started = debug.then(std::time::Instant::now);
        let res = self.t.send(&HttpRequest {
            method: method.into(),
            url: url.into(),
            headers: vec![
                ("Authorization".to_string(), format!("Bearer {}", self.token)),
                ("Content-Type".to_string(), ctype.into()),
            ],
            body,
        });
        if let Some(t0) = started {
            let ms = t0.elapsed().as_millis();
            match &res {
                Ok(r) => self.push_trace(format!(
                    "{method} {url} -> HTTP {} ({ms}ms, {}B)",
                    r.status,
                    r.body.len()
                )),
                Err(e) => self.push_trace(format!("{method} {url} -> ERROR ({ms}ms): {e}")),
            }
        }
        res
    }

    fn send(&mut self, method: &str, url: &str, body: Vec<u8>, ctype: &str) -> HttpResponse {
        self.send_res(method, url, body, ctype)
            .unwrap_or(HttpResponse {
                status: 0,
                body: Vec::new(),
            })
    }

    /// (file id, decoded path) for every file in the synced folder.
    /// BUG-R3-06: paginate `nextPageToken` (capped) instead of silently
    /// dropping everything past the first 1000 entries.
    fn enumerate(&mut self) -> Vec<(String, String)> {
        if let Some(cached) = &self.cache {
            return cached.clone();
        }
        let mut out = Vec::new();
        let mut token: Option<String> = None;
        for _page in 0..100 {
            let mut url = format!(
                "https://www.googleapis.com/drive/v3/files?spaces=drive&pageSize=1000&fields=nextPageToken,files(id,name)&q={}",
                urlencoding(&format!(
                    "'{}' in parents and trashed = false",
                    self.folder_or_root()
                ))
            );
            if let Some(t) = &token {
                url.push_str(&format!("&pageToken={}", urlencoding(t)));
            }
            let resp = self.send("GET", &url, Vec::new(), "application/json");
            if !(200..300).contains(&resp.status) {
                return out;
            }
            let Ok(v) = serde_json::from_slice::<serde_json::Value>(&resp.body) else {
                return out;
            };
            for f in v["files"].as_array().into_iter().flatten() {
                if let (Some(id), Some(name)) = (f["id"].as_str(), f["name"].as_str()) {
                    if crate::valid_id(id) {
                        out.push((id.to_string(), Self::decode(name)));
                    }
                }
            }
            token = v["nextPageToken"].as_str().map(|s| s.to_string());
            if token.is_none() {
                break;
            }
        }
        self.cache = Some(out.clone());
        out
    }
}

/// Minimal percent-encoding for query values (RFC 3986 unreserved safe).
fn urlencoding(s: &str) -> String {
    let mut out = String::new();
    for b in s.as_bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(*b as char)
            }
            _ => out.push_str(&format!("%{:02X}", b)),
        }
    }
    out
}

impl RemoteStore for DriveStore {
    fn kind(&self) -> ProviderKind {
        ProviderKind::GoogleDrive
    }
    fn available(&self) -> bool {
        !self.token.trim().is_empty()
    }
    fn read(&mut self, path: &str) -> Option<Vec<u8>> {
        if path.is_empty() || !safe_remote_path(path) {
            return None;
        }
        let id = self
            .enumerate()
            .into_iter()
            .find(|(_, p)| p == path)
            .map(|(id, _)| id)?;
        let resp = self.send(
            "GET",
            &format!("https://www.googleapis.com/drive/v3/files/{id}?alt=media"),
            Vec::new(),
            "application/json",
        );
        if (200..300).contains(&resp.status) {
            Some(resp.body)
        } else {
            None
        }
    }
    fn write(&mut self, path: &str, bytes: &[u8]) -> Result<(), String> {
        if path.is_empty() || !safe_remote_path(path) {
            return Err(format!("unsafe Drive path: {path:?}"));
        }
        let existing = self
            .enumerate()
            .into_iter()
            .find(|(_, p)| p == path)
            .map(|(id, _)| id);
        match existing {
            Some(id) => {
                let resp = self.send(
                    "PATCH",
                    &format!(
                        "https://www.googleapis.com/upload/drive/v3/files/{id}?uploadType=media"
                    ),
                    bytes.to_vec(),
                    "application/octet-stream",
                );
                if (200..300).contains(&resp.status) {
                    Ok(())
                } else {
                    Err(format!("drive patch -> {}", resp.status))
                }
            }
            None => {
                // multipart/related: metadata part + content part in one POST
                let meta = serde_json::json!({
                    "name": Self::encode(path),
                    "parents": [self.folder_or_root()],
                    "mimeType": "application/octet-stream",
                });
                let mut boundary = "gpen_boundary".to_string();
                let mut attempt = 0u32;
                while bytes
                    .windows(boundary.len())
                    .any(|w| w == boundary.as_bytes())
                {
                    attempt += 1;
                    boundary = format!("gpen_boundary_{attempt}");
                }
                let mut body: Vec<u8> = format!(
                    "--{boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n{meta}\r\n--{boundary}\r\nContent-Type: application/octet-stream\r\n\r\n"
                )
                .into_bytes();
                body.extend_from_slice(bytes);
                body.extend_from_slice(format!("\r\n--{boundary}--\r\n").as_bytes());
                let resp = self.send(
                    "POST",
                    "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart",
                    body,
                    &format!("multipart/related; boundary={boundary}"),
                );
                if (200..300).contains(&resp.status) {
                    // keep the session cache warm so the next sync does not
                    // re-list the folder after every create
                    if let Ok(v) =
                        serde_json::from_slice::<serde_json::Value>(&resp.body)
                    {
                        if let Some(id) = v["id"].as_str().filter(|id| crate::valid_id(id)) {
                            self.cache
                                .get_or_insert_with(Vec::new)
                                .push((id.to_string(), path.to_string()));
                        }
                    }
                    Ok(())
                } else {
                    Err(format!("drive create -> {}", resp.status))
                }
            }
        }
    }
    fn remove(&mut self, path: &str) {
        if path.is_empty() || !safe_remote_path(path) {
            return;
        }
        if let Some((id, _)) = self.enumerate().into_iter().find(|(_, p)| p == path) {
            self.send(
                "DELETE",
                &format!("https://www.googleapis.com/drive/v3/files/{id}"),
                Vec::new(),
                "application/json",
            );
            if let Some(cache) = &mut self.cache {
                cache.retain(|(fid, _)| *fid != id);
            }
        }
    }
    fn list(&mut self, prefix: &str) -> Vec<String> {
        let pre = prefix.trim_matches('/').to_string();
        // IMP-03 segment boundary: `books/b1` must not match `books/b10/...`
        let mut out: Vec<String> = self
            .enumerate()
            .into_iter()
            .map(|(_, p)| p)
            .filter(|p| {
                pre.is_empty()
                    || *p == pre
                    || p.starts_with(&format!("{pre}/"))
            })
            .collect();
        out.sort();
        out
    }
    fn test_connection(&mut self) -> Result<String, String> {
        if self.token.trim().is_empty() {
            return Err("Google Drive needs an access token".into());
        }
        let url = format!(
            "https://www.googleapis.com/drive/v3/files?spaces=drive&pageSize=1&fields=files(id)&q={}",
            urlencoding(&format!(
                "'{}' in parents and trashed = false",
                self.folder_or_root()
            ))
        );
        let resp = self.send_res("GET", &url, Vec::new(), "application/json")?;
        match resp.status {
            200..=299 => Ok(format!("Connected (HTTP {})", resp.status)),
            401 | 403 => Err(format!(
                "Google Drive auth failed (HTTP {}) — check access token",
                resp.status
            )),
            404 => Err("Google Drive folder not found (HTTP 404) — check Folder ID".into()),
            s => Err(format!("Google Drive returned HTTP {s}")),
        }
    }
    fn take_trace(&mut self) -> Vec<String> {
        std::mem::take(&mut self.trace)
    }
}

/// iCloud Drive: native-shell only (CloudKit / NSFilePresenter). Capability
/// probe per AGENTS.md rule 5 — outside iOS the provider says unavailable
/// instead of pretending to work.
pub struct ICloudStore;

impl RemoteStore for ICloudStore {
    fn kind(&self) -> ProviderKind {
        ProviderKind::ICloud
    }
    fn available(&self) -> bool {
        cfg!(target_os = "ios")
    }
    fn read(&mut self, _path: &str) -> Option<Vec<u8>> {
        None
    }
    fn write(&mut self, _path: &str, _bytes: &[u8]) -> Result<(), String> {
        Err("iCloud storage requires the native iOS shell (CloudKit); deferred".into())
    }
    fn remove(&mut self, _path: &str) {}
    fn list(&mut self, _prefix: &str) -> Vec<String> {
        Vec::new()
    }
}

/// Remote store stand-in for kinds that are not remote (`Local`): the local
/// root is the source of truth, so "syncing" onto itself is a no-op that the
/// capability probe marks unavailable.
pub struct NullRemote;

impl RemoteStore for NullRemote {
    fn kind(&self) -> ProviderKind {
        ProviderKind::Local
    }
    fn available(&self) -> bool {
        false
    }
    fn read(&mut self, _path: &str) -> Option<Vec<u8>> {
        None
    }
    fn write(&mut self, _path: &str, _bytes: &[u8]) -> Result<(), String> {
        Err("local storage is not a remote provider".into())
    }
    fn remove(&mut self, _path: &str) {}
    fn list(&mut self, _prefix: &str) -> Vec<String> {
        Vec::new()
    }
}

// ── SEC-TOFU-01 — SFTP known-hosts pinning ────────────────────────
/// Pin-file location; overridable once by the app layer (tests / custom
/// config dirs). Default mirrors `sketchist-ffi`'s XDG config dir choice.
static HOST_KEY_FILE: std::sync::OnceLock<std::path::PathBuf> = std::sync::OnceLock::new();

pub fn set_sftp_host_key_file(path: std::path::PathBuf) {
    let _ = HOST_KEY_FILE.set(path);
}

fn host_key_file() -> std::path::PathBuf {
    if let Some(p) = HOST_KEY_FILE.get() {
        return p.clone();
    }
    if cfg!(target_os = "ios") {
        if let Ok(h) = std::env::var("HOME") {
            if !h.is_empty() {
                return std::path::Path::new(&h)
                    .join("Library")
                    .join("Application Support")
                    .join("sketchist")
                    .join("sftp_known_hosts");
            }
        }
    }
    let base = std::env::var("XDG_CONFIG_HOME")
        .ok()
        .filter(|s| !s.is_empty())
        .map(std::path::PathBuf::from)
        .or_else(|| std::env::var("HOME").ok().map(|h| std::path::Path::new(&h).join(".config")))
        .unwrap_or_else(|| std::path::PathBuf::from("."));
    base.join("sketchist").join("sftp_known_hosts")
}

/// Pinned-key decision (pure; unit-tested).
pub enum TofuVerdict {
    /// First contact: accept and pin.
    AcceptNew,
    /// Matches the pinned fingerprint.
    Trust,
    /// Key changed / duplicated pin — refuse.
    Reject(String),
}

fn tofu_verdict(pins: &[(String, String)], hostport: &str, fp_hex: &str) -> TofuVerdict {
    let matching: Vec<&str> = pins
        .iter()
        .filter(|(h, _)| h == hostport)
        .map(|(_, f)| f.as_str())
        .collect();
    match matching.as_slice() {
        [] => TofuVerdict::AcceptNew,
        [one] if *one == fp_hex => TofuVerdict::Trust,
        _ => TofuVerdict::Reject(format!(
            "SFTP host key for {hostport} CHANGED (possible man-in-the-middle). \n\
             pinned: {}\n  got: {fp_hex}\n\
             If this change is legitimate, delete the {hostport} line from {}",
            matching.join(" | "),
            host_key_file().display()
        )),
    }
}

/// TOFU handler: compares the server key's SHA-256 fingerprint against the
/// pin file; pins on first sight, aborts on mismatch. Detailed rejection
/// reasons are stashed in `reject` (russh's Error enum carries no payload we
/// can surface) and re-raised by [`SftpStore::run`].
struct SftpTofu {
    hostport: String,
    reject: std::sync::Arc<std::sync::Mutex<Option<String>>>,
}

impl russh::client::Handler for SftpTofu {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        server_public_key: &russh::keys::PublicKeyOrCertificate,
    ) -> Result<bool, Self::Error> {
        let fp = server_public_key
            .public_key()
            .fingerprint(russh::keys::HashAlg::Sha256)
            .to_string();
        static TOFU_LOCK: std::sync::OnceLock<std::sync::Mutex<()>> = std::sync::OnceLock::new();
        let _guard = TOFU_LOCK
            .get_or_init(|| std::sync::Mutex::new(()))
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let path = host_key_file();
        let existing = match std::fs::read_to_string(&path) {
            Ok(s) => s,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => String::new(),
            Err(e) => {
                *self.reject.lock().unwrap_or_else(|e| e.into_inner()) = Some(format!(
                    "cannot read SFTP host-key pins from {}: {e}",
                    path.display()
                ));
                return Err(russh::Error::Inconsistent);
            }
        };
        let pins: Vec<(String, String)> = existing
            .lines()
            .filter_map(|l| l.trim().split_once(' ').map(|(h, f)| (h.to_string(), f.split_whitespace().next().unwrap_or("").to_string())))
            .collect();
        match tofu_verdict(&pins, &self.hostport, &fp) {
            TofuVerdict::Trust => Ok(true),
            TofuVerdict::AcceptNew => {
                if let Some(parent) = path.parent() {
                    let _ = std::fs::create_dir_all(parent);
                }
                use std::io::Write;
                let mut opts = std::fs::OpenOptions::new();
                opts.create(true).append(true);
                #[cfg(unix)]
                {
                    use std::os::unix::fs::OpenOptionsExt;
                    opts.mode(0o600);
                }
                match opts.open(&path).and_then(|mut f| {
                    writeln!(f, "{} {}", self.hostport, fp)?;
                    f.sync_all()
                }) {
                    Ok(()) => Ok(true),
                    // Cannot persist the pin → do not silently run unpinned.
                    Err(e) => {
                        *self.reject.lock().unwrap_or_else(|e| e.into_inner()) = Some(format!(
                            "cannot write SFTP host-key pins to {}: {e}",
                            path.display()
                        ));
                        Err(russh::Error::Inconsistent)
                    }
                }
            }
            TofuVerdict::Reject(msg) => {
                *self.reject.lock().unwrap_or_else(|e| e.into_inner()) = Some(msg);
                Err(russh::Error::Inconsistent)
            }
        }
    }
}
/// SFTP endpoint store — pure-Rust SSH (`russh`) behind a per-operation
/// blocking bridge: the provider surface is sync (FFI side) and one fresh
/// session per operation keeps that trivial at comic-library volumes.
/// Password auth with **known-hosts TOFU** (SEC-TOFU-01, restoring the
/// behavior the TS-era Electron SFTP had): the first connection to a host
/// pins its key fingerprint in the pin file; any later key change aborts
/// the connection with a remediation message until the stale line is
/// removed. The URL's optional path component scopes every operation.
pub struct SftpStore {
    url: String,
    user: String,
    pass: String,
}

#[cfg(test)]
mod tofu_tests {
    use super::*;

    #[test]
    fn first_contact_pins() {
        assert!(matches!(tofu_verdict(&[], "nas:22", "aa"), TofuVerdict::AcceptNew));
    }

    #[test]
    fn pinned_match_trusts() {
        let pins = vec![("nas:22".to_string(), "aa".to_string()), ("other:22".to_string(), "bb".to_string())];
        assert!(matches!(tofu_verdict(&pins, "nas:22", "aa"), TofuVerdict::Trust));
    }

    #[test]
    fn changed_key_rejects() {
        let pins = vec![("nas:22".to_string(), "aa".to_string())];
        match tofu_verdict(&pins, "nas:22", "zz") {
            TofuVerdict::Reject(msg) => assert!(msg.contains("CHANGED") && msg.contains("nas:22")),
            _ => panic!("expected Reject"),
        }
    }

    #[test]
    fn duplicate_pins_reject() {
        let pins = vec![("nas:22".to_string(), "aa".to_string()), ("nas:22".to_string(), "bb".to_string())];
        assert!(matches!(tofu_verdict(&pins, "nas:22", "aa"), TofuVerdict::Reject(_)));
    }
}

impl SftpStore {
    pub fn new(cfg: &ProviderConfig) -> Self {
        Self {
            url: cfg.url.clone(),
            user: cfg.user.clone(),
            pass: cfg.pass.clone(),
        }
    }

    /// Resolve the endpoint URL against a sync-relative path.
    fn full_path(&self, path: &str) -> Result<String, String> {
        if !safe_remote_path(path) {
            return Err(format!("unsafe SFTP path: {path:?}"));
        }
        let (_host, _port, base) = normalize_sftp_url(&self.url)
            .ok_or_else(|| "SFTP endpoint has no host URL".to_string())?;
        let p = path.trim_matches('/');
        if p.is_empty() {
            return Ok(base);
        }
        if base == "/" {
            return Ok(format!("/{p}"));
        }
        Ok(format!("{}/{p}", base.trim_end_matches('/')))
    }

    /// One blocking SFTP session: connect → authenticate → open the sftp
    /// subsystem channel → run `f`. russh is async and the provider surface
    /// is sync, so each op gets a fresh current-thread runtime + session.
    fn run<O>(
        &self,
        f: impl FnOnce(
            russh_sftp::client::SftpSession,
        ) -> std::pin::Pin<Box<dyn std::future::Future<Output = Result<O, russh_sftp::client::error::Error>> + Send>>,
    ) -> Result<O, String> {
        let (host, port, _base) = normalize_sftp_url(&self.url)
            .ok_or_else(|| "SFTP endpoint has no host URL".to_string())?;
        let user = self.user.clone();
        let pass = self.pass.clone();
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|e| format!("sftp runtime: {e}"))?;
        let reject = std::sync::Arc::new(std::sync::Mutex::new(None::<String>));
        rt.block_on(async move {
            tokio::time::timeout(std::time::Duration::from_secs(60), async move {
                let mut handle = match russh::client::connect(
                    std::sync::Arc::new(russh::client::Config::default()),
                    (host.as_str(), port),
                    SftpTofu {
                        hostport: format!("{host}:{port}"),
                        reject: reject.clone(),
                    },
                )
                .await
                {
                    Ok(h) => h,
                    Err(e) => {
                        // Surface the TOFU verdict (changed key, unwritable pin
                        // file) verbatim when the handler stashed one.
                        if let Some(msg) = reject.lock().unwrap_or_else(|e| e.into_inner()).take() {
                            return Err(msg);
                        }
                        return Err(format!("sftp connect {host}:{port}: {e}"));
                    }
                };
                if !matches!(
                    handle
                        .authenticate_password(&user, &pass)
                        .await
                        .map_err(|e| format!("sftp auth: {e}"))?,
                    russh::client::AuthResult::Success
                ) {
                    return Err("SFTP authentication failed (check user/password)".to_string());
                }
                let channel = handle
                    .channel_open_session()
                    .await
                    .map_err(|e| format!("sftp channel: {e}"))?;
                channel
                    .request_subsystem(true, "sftp")
                    .await
                    .map_err(|e| format!("sftp subsystem: {e}"))?;
                let sftp = russh_sftp::client::SftpSession::new(channel.into_stream())
                    .await
                    .map_err(|e| format!("sftp session: {e}"))?;
                f(sftp).await.map_err(|e| e.to_string())
            })
            .await
            .map_err(|_| "sftp operation timed out".to_string())?
        })
    }
}

impl RemoteStore for SftpStore {
    fn kind(&self) -> ProviderKind {
        ProviderKind::Sftp
    }

    fn available(&self) -> bool {
        !self.url.trim().is_empty()
    }

    fn read(&mut self, path: &str) -> Option<Vec<u8>> {
        use tokio::io::AsyncReadExt;
        let full = self.full_path(path).ok()?;
        let buf = self
            .run(move |sftp| {
                Box::pin(async move {
                    let file = sftp
                        .open_with_flags(&full, russh_sftp::protocol::OpenFlags::READ)
                        .await?;
                    let mut limited = file.take(MAX_SFTP_READ_BYTES + 1);
                    let mut buf = Vec::new();
                    limited.read_to_end(&mut buf).await?;
                    Ok(buf)
                })
            })
            .ok()?;
        if buf.len() as u64 > MAX_SFTP_READ_BYTES {
            None
        } else {
            Some(buf)
        }
    }

    fn write(&mut self, path: &str, bytes: &[u8]) -> Result<(), String> {
        use tokio::io::AsyncWriteExt;
        if let Some((parent, _)) = path.rsplit_once('/') {
            if !parent.is_empty() {
                self.ensure_dir(parent)?;
            }
        }
        let full = self.full_path(path)?;
        let data = bytes.to_vec();
        self.run(move |sftp| {
            Box::pin(async move {
                let mut file = sftp
                    .open_with_flags(
                        &full,
                        russh_sftp::protocol::OpenFlags::CREATE
                            | russh_sftp::protocol::OpenFlags::TRUNCATE
                            | russh_sftp::protocol::OpenFlags::WRITE,
                    )
                    .await?;
                file.write_all(&data).await?;
                file.flush().await?;
                let _ = file.shutdown().await;
                Ok(())
            })
        })
    }

    fn remove(&mut self, path: &str) {
        if let Ok(p) = self.full_path(path) {
            let dir = p.clone();
            let _ = self.run(move |sftp| {
                Box::pin(async move { sftp.remove_file(&p).await })
            });
            let _ = self.run(move |sftp| {
                Box::pin(async move { sftp.remove_dir(&dir).await })
            });
        }
    }

    fn list(&mut self, prefix: &str) -> Vec<String> {
        let Ok(base) = self.full_path("") else {
            return Vec::new();
        };
        let Ok(start) = self.full_path(prefix) else {
            return Vec::new();
        };
        self.run(move |sftp| {
            let base2 = base.clone();
            Box::pin(async move {
                let mut out: Vec<String> = Vec::new();
                let mut stack = vec![(start, 0usize)];
                let mut visited = std::collections::HashSet::new();
                let mut entries_seen = 0usize;
                while let Some((dir, depth)) = stack.pop() {
                    if depth > MAX_SFTP_LIST_DEPTH || !visited.insert(dir.clone()) {
                        continue;
                    }
                    for entry in sftp.read_dir(&dir).await? {
                        entries_seen += 1;
                        if entries_seen > MAX_SFTP_LIST_ENTRIES {
                            return Err(std::io::Error::new(
                                std::io::ErrorKind::InvalidData,
                                "SFTP listing entry cap exceeded",
                            )
                            .into());
                        }
                        let name = entry.file_name().to_string();
                        if name.is_empty() || name == "." || name == ".." {
                            continue;
                        }
                        let child = if dir.ends_with('/') {
                            format!("{dir}{name}")
                        } else {
                            format!("{dir}/{name}")
                        };
                        let Ok(meta) = sftp.symlink_metadata(&child).await else {
                            continue;
                        };
                        if meta.is_symlink() {
                            continue;
                        }
                        if meta.is_dir() {
                            stack.push((child, depth + 1));
                        } else {
                            let rel = child
                                .strip_prefix(base2.trim_end_matches('/'))
                                .unwrap_or(&child)
                                .trim_start_matches('/')
                                .to_string();
                            if safe_remote_path(&rel) {
                                out.push(rel);
                            }
                        }
                    }
                }
                Ok(out)
            })
        })
        .unwrap_or_default()
    }

    fn ensure_dir(&mut self, dir: &str) -> Result<(), String> {
        let full = self.full_path(dir)?;
        self.run(move |sftp| {
            Box::pin(async move {
                // create_dir is one level deep — walk the path so nested sync
                // dirs (`.books/<id>/…`) work; an existing dir is fine,
                // anything else fails fast (the test probe relies on this).
                let mut acc = String::new();
                for part in full.trim_matches('/').split('/') {
                    acc.push('/');
                    acc.push_str(part);
                    if let Err(e) = sftp.create_dir(&acc).await {
                        let exists = sftp
                            .metadata(&acc)
                            .await
                            .map(|m| m.is_dir())
                            .unwrap_or(false);
                        if !exists {
                            return Err(e);
                        }
                    }
                }
                Ok(())
            })
        })
        .map(|_| ())
    }
}

/// Build the remote store for a config; `Local` yields an unavailable stub
/// (the local root is the source of truth, never "synced" onto itself).
pub fn build_remote(
    cfg: &ProviderConfig,
    t: Box<dyn Transport>,
) -> Box<dyn RemoteStore> {
    // Loaded JSON is untrusted input. Never construct a network client for an
    // invalid legacy/edited configuration, even if a caller forgot to validate.
    if cfg.validate().is_err() {
        return Box::new(NullRemote);
    }
    match cfg.kind {
        ProviderKind::WebDav => {
            Box::new(WebDavStore::new(cfg.url.clone(), cfg.user.clone(), cfg.pass.clone(), t))
        }
        ProviderKind::GoogleDrive => {
            Box::new(DriveStore::new(cfg.token.clone(), cfg.folder.clone(), t))
        }
        ProviderKind::ICloud => Box::new(ICloudStore {}),
        ProviderKind::Sftp => Box::new(SftpStore::new(cfg)),
        ProviderKind::Local => Box::new(NullRemote),
    }
}

/// Sync outcome reported to the UI.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct SyncReport {
    pub pushed: usize,
    pub pulled: usize,
    pub conflicts: Vec<String>,
    pub errors: Vec<String>,
    #[serde(default)]
    pub trace: Vec<String>,
}

/// SEC-R3-01: paths that must never enter (or leave) a remote sync —
/// provider credentials, temp/atomic-write leftovers, and hidden files.
pub fn is_sync_excluded(path: &str) -> bool {
    let p = path.to_ascii_lowercase();
    if p.is_empty() {
        return true;
    }
    p.starts_with("settings/")
        || p.starts_with("sync-state/")
        || p.contains(".gpen-tmp-")
        || p.ends_with(".tmp")
        || p.split('/').any(|seg| seg.starts_with('.'))
}

/// Two-way sync of a `PageStore` subtree against a remote.
///
/// - Probes connectivity/auth once upfront so unreachable or unauthorized
///   endpoints fail fast with an actionable error instead of hanging for every
///   file in the library.
/// - Single-file prefix (e.g. `exports/b1-p1.png`): uploads just that file
///   directly without scanning the whole library.
/// - Directory/full sync: lists remote files once upfront (scoped to
///   Sketchist's own directories on WebDAV roots), skips wasted `GET`s for
///   files not yet on the remote, records conflicts (local wins), and pulls
///   missing remote files.
pub fn sync_two_way(
    local: &mut dyn crate::PageStore,
    remote: &mut dyn RemoteStore,
    prefix: &str,
) -> SyncReport {
    let mut rep = SyncReport {
        pushed: 0,
        pulled: 0,
        conflicts: Vec::new(),
        errors: Vec::new(),
        trace: Vec::new(),
    };
    if !remote.available() {
        rep.errors
            .push(format!("{} provider unavailable", remote.kind().label()));
        rep.trace = remote.take_trace();
        return rep;
    }
    if let Err(e) = remote.test_connection() {
        rep.errors.push(e);
        rep.trace = remote.take_trace();
        return rep;
    }
    let norm_prefix = prefix.trim_matches('/');
    let local_files = local.list(norm_prefix);

    // Fast path for exporting a single file (e.g. `exports/b1-p1.png`):
    // upload directly without scanning remote directories.
    if !norm_prefix.is_empty()
        && local_files.len() == 1
        && local_files[0] == norm_prefix
        && !is_sync_excluded(norm_prefix)
    {
        if let Some(bytes) = local.read(norm_prefix) {
            match remote.write(norm_prefix, &bytes) {
                Ok(()) => rep.pushed += 1,
                Err(e) => rep.errors.push(e),
            }
        }
        rep.trace = remote.take_trace();
        return rep;
    }

    let remote_files = remote.list_for_sync(norm_prefix);
    let remote_set: std::collections::HashSet<&str> =
        remote_files.iter().map(|s| s.as_str()).collect();
    let mut consec_errors = 0usize;

    for path in local_files {
        // SEC-R3-01 defense-in-depth: credentials/internal files must never
        // be pushed or pulled even if an older run left them in the root.
        if is_sync_excluded(&path) {
            continue;
        }
        let Some(bytes) = local.read(&path) else { continue };
        let write_res = if !remote_set.contains(path.as_str()) {
            // File does not exist on the remote yet: skip the wasted GET.
            Some(remote.write(&path, &bytes))
        } else {
            match remote.read(&path) {
                None => Some(remote.write(&path, &bytes)),
                Some(rb) if rb != bytes => {
                    rep.conflicts.push(path.clone());
                    Some(remote.write(&path, &bytes))
                }
                Some(_) => None,
            }
        };
        if let Some(res) = write_res {
            match res {
                Ok(()) => {
                    rep.pushed += 1;
                    consec_errors = 0;
                }
                Err(e) => {
                    rep.errors.push(e);
                    consec_errors += 1;
                    if consec_errors >= 3 {
                        rep.errors.push(
                            "Sync aborted after 3 consecutive remote errors".into(),
                        );
                        rep.trace = remote.take_trace();
                        return rep;
                    }
                }
            }
        }
    }
    for path in remote_files {
        if is_sync_excluded(&path) {
            continue;
        }
        if local.read(&path).is_some() {
            continue;
        }
        if let Some(rb) = remote.read(&path) {
            if local.write(&path, &rb).is_ok() {
                rep.pulled += 1;
            } else {
                rep.errors.push(format!("local write failed: {path}"));
            }
        }
    }
    rep.trace = remote.take_trace();
    rep
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{LocalFsStore, PageStore};
    use std::collections::HashMap;
    use std::sync::Mutex;

    /// Map-backed WebDAV-ish fake: PUT/GET/DELETE/MKCOL/PROPFIND over a URL
    /// keyed file map; PROPFIND returns d:href entries at depth 1.
    #[derive(Default)]
    struct FakeDav {
        files: Mutex<HashMap<String, Vec<u8>>>,
        mkcols: Mutex<Vec<String>>,
    }

    impl Transport for FakeDav {
        fn send(&self, req: &HttpRequest) -> Result<HttpResponse, String> {
            match req.method.as_str() {
                "PUT" => {
                    self.files
                        .lock()
                        .unwrap()
                        .insert(req.url.clone(), req.body.clone());
                    Ok(HttpResponse { status: 201, body: Vec::new() })
                }
                "GET" => {
                    let f = self.files.lock().unwrap();
                    match f.get(&req.url) {
                        Some(b) => Ok(HttpResponse { status: 200, body: b.clone() }),
                        None => Ok(HttpResponse { status: 404, body: Vec::new() }),
                    }
                }
                "DELETE" => {
                    self.files.lock().unwrap().remove(&req.url);
                    Ok(HttpResponse { status: 204, body: Vec::new() })
                }
                "MKCOL" => {
                    self.mkcols.lock().unwrap().push(req.url.clone());
                    Ok(HttpResponse { status: 201, body: Vec::new() })
                }
                "PROPFIND" => {
                    let base = req.url.clone();
                    let mut xml =
                        String::from("<d:multistatus xmlns:d=\"DAV:\"><d:response><d:href>");
                    xml.push_str(&base);
                    xml.push_str("/</d:href></d:response>");
                    let files = self.files.lock().unwrap();
                    let b = base.trim_end_matches('/').to_string();
                    let mut kids: Vec<String> = Vec::new();
                    for url in files.keys() {
                        let rest = url
                            .strip_prefix(&base)
                            .unwrap_or("")
                            .trim_start_matches('/')
                            .to_string();
                        if rest.is_empty() {
                            continue;
                        }
                        let first = rest.split('/').next().unwrap_or("").to_string();
                        if rest.contains('/') {
                            kids.push(format!("{b}/{first}/"));
                        } else {
                            kids.push(url.clone());
                        }
                    }
                    kids.sort();
                    kids.dedup();
                    for k in kids {
                        xml.push_str(&format!("<d:response><d:href>{k}</d:href></d:response>"));
                    }
                    xml.push_str("</d:multistatus>");
                    Ok(HttpResponse { status: 207, body: xml.into_bytes() })
                }
                _ => Ok(HttpResponse { status: 501, body: Vec::new() }),
            }
        }
    }

    /// Map-backed Drive fake keyed by Drive file name (paths with '~').
    #[derive(Default)]
    struct FakeDrive {
        files: Mutex<HashMap<String, (String, Vec<u8>)>>, // name -> (id, bytes)
        next: Mutex<u32>,
    }

    impl Transport for FakeDrive {
        fn send(&self, req: &HttpRequest) -> Result<HttpResponse, String> {
            let url = req.url.as_str();
            if url.contains("/drive/v3/files?") && req.method == "GET" {
                let f = self.files.lock().unwrap();
                let files: Vec<serde_json::Value> = f
                    .keys()
                    .map(|n| {
                        let (id, _) = &f[n];
                        serde_json::json!({ "id": id, "name": n })
                    })
                    .collect();
                let body = serde_json::json!({ "files": files }).to_string();
                return Ok(HttpResponse { status: 200, body: body.into_bytes() });
            }
            if url.contains("uploadType=multipart") && req.method == "POST" {
                let text = String::from_utf8_lossy(&req.body).into_owned();
                let name = text
                    .split("\"name\":\"")
                    .nth(1)
                    .and_then(|s| s.split('\"').next())
                    .unwrap_or("unknown")
                    .to_string();
                let content = text
                    .rsplit_once("\r\n\r\n")
                    .map(|(_, tail)| tail.to_string())
                    .unwrap_or_default();
                let content = content.trim_end_matches("\r\n--gpen_boundary--\r\n");
                let id = {
                    let mut n = self.next.lock().unwrap();
                    *n += 1;
                    format!("id{n}")
                };
                let resp_id = id.clone();
                self.files
                    .lock()
                    .unwrap()
                    .insert(name, (id, content.as_bytes().to_vec()));
                return Ok(HttpResponse {
                    status: 200,
                    body: format!("{{\"id\":\"{resp_id}\"}}").into_bytes(),
                });
            }
            if url.contains("?alt=media") && req.method == "GET" {
                let f = self.files.lock().unwrap();
                let id = url
                    .split("/files/")
                    .nth(1)
                    .and_then(|s| s.split('?').next())
                    .unwrap_or("");
                for (fid, bytes) in f.values() {
                    if fid == id {
                        return Ok(HttpResponse { status: 200, body: bytes.clone() });
                    }
                }
                return Ok(HttpResponse { status: 404, body: Vec::new() });
            }
            if url.contains("uploadType=media") && req.method == "PATCH" {
                let f = self.files.lock().unwrap();
                let id = url
                    .split("/files/")
                    .nth(1)
                    .and_then(|s| s.split('?').next())
                    .unwrap_or("");
                for (name, (fid, _)) in f.iter() {
                    if fid == id {
                        let mut f2 = f.clone();
                        f2.insert(
                            name.clone(),
                            (fid.clone(), req.body.clone()),
                        );
                        drop(f);
                        *self.files.lock().unwrap() = f2;
                        return Ok(HttpResponse { status: 200, body: Vec::new() });
                    }
                }
                return Ok(HttpResponse { status: 404, body: Vec::new() });
            }
            if url.contains("/drive/v3/files/") && req.method == "DELETE" {
                let id = url.split('/').next_back().unwrap_or("");
                let mut f = self.files.lock().unwrap();
                f.retain(|_, (fid, _)| fid != id);
                return Ok(HttpResponse { status: 204, body: Vec::new() });
            }
            Ok(HttpResponse { status: 501, body: Vec::new() })
        }
    }

    fn dav(cfg_url: &str, t: Box<FakeDav>) -> WebDavStore {
        WebDavStore::new(cfg_url.into(), "u".into(), "p".into(), t)
    }

    #[test]
    fn webdav_roundtrip_write_read_remove_list() {
        let t = Box::new(FakeDav::default());
        let mut s = dav("https://nas.example/dav/gpen", t);
        assert!(s.available());
        s.write("books/b1/book.json", b"{}") .unwrap();
        s.write("books/b2/book.json", b"{2}").unwrap();
        s.write("settings/cells.json", b"{3}").unwrap();
        assert_eq!(s.read("books/b1/book.json").as_deref(), Some(&b"{}"[..]));
        let all = s.list("");
        assert_eq!(
            all,
            vec![
                "books/b1/book.json",
                "books/b2/book.json",
                "settings/cells.json"
            ]
        );
        assert_eq!(s.list("books"), vec!["books/b1/book.json", "books/b2/book.json"]);
        s.remove("books/b1/book.json");
        assert_eq!(s.read("books/b1/book.json"), None);
        assert_eq!(s.list(""), vec!["books/b2/book.json", "settings/cells.json"]);
    }

    #[test]
    fn webdav_missing_url_is_unavailable() {
        let t = Box::new(FakeDav::default());
        let s = WebDavStore::new("".into(), String::new(), String::new(), t);
        assert!(!s.available());
    }

    #[test]
    fn drive_roundtrip_encodes_paths_and_patches_updates() {
        let t = Box::new(FakeDrive::default());
        let mut s = DriveStore::new("tok".into(), "folder1".into(), t);
        assert!(s.available());
        s.write("books/b1/book.json", b"one").unwrap();
        assert_eq!(s.read("books/b1/book.json").as_deref(), Some(&b"one"[..]));
        assert_eq!(s.list(""), vec!["books/b1/book.json"]);
        // second write must PATCH (update), not create a duplicate name
        s.write("books/b1/book.json", b"two").unwrap();
        assert_eq!(s.read("books/b1/book.json").as_deref(), Some(&b"two"[..]));
        assert_eq!(s.list(""), vec!["books/b1/book.json"]);
        s.remove("books/b1/book.json");
        assert_eq!(s.list(""), Vec::<String>::new());
        assert_eq!(s.read("books/b1/book.json"), None);
    }

    #[test]
    fn icloud_is_capability_probed() {
        let mut s = ICloudStore {};
        assert_eq!(s.available(), cfg!(target_os = "ios"));
        assert!(s.write("a", b"b").is_err());
        assert_eq!(s.list(""), Vec::<String>::new());
        assert_eq!(s.read("a"), None);
    }

    fn temp_root(tag: &str) -> std::path::PathBuf {
        let p = std::env::temp_dir().join(format!(
            "gpen-prov-{tag}-{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&p).unwrap();
        p
    }

    #[test]
    fn normalize_sftp_url_parses_host_port_path() {
        assert_eq!(
            normalize_sftp_url("sftp://nas.example:2222/books"),
            Some(("nas.example".into(), 2222, "/books".into()))
        );
        assert_eq!(
            normalize_sftp_url("bare.host"),
            Some(("bare.host".into(), 22, "/".into()))
        );
        assert_eq!(
            normalize_sftp_url("ssh://user@host/books/"),
            Some(("host".into(), 22, "/books".into()))
        );
        assert_eq!(normalize_sftp_url(""), None);
        assert_eq!(normalize_sftp_url("sftp://host:notaport"), None);
    }

    #[test]
    fn sync_two_way_pushes_pulls_and_reports_conflicts() {
        let root = temp_root("sync");
        let mut local = LocalFsStore::new(&root);
        local.write("books/b1/book.json", b"local-v1").unwrap();
        let t = Box::new(FakeDav::default());
        {
            let mut remote = dav("https://x/dav", t);
            // remote holds a divergent version of the same file + a new one
            remote
                .write("books/b1/book.json", b"remote-v0")
                .unwrap();
            remote.write("books/b2/book.json", b"remote-only").unwrap();
            let mut local = LocalFsStore::new(&root);
            let rep = sync_two_way(&mut local, &mut remote, "");
            assert_eq!(rep.pushed, 1, "local wins and overwrites remote");
            assert_eq!(rep.conflicts, vec!["books/b1/book.json"]);
            assert_eq!(rep.pulled, 1, "remote-only file lands locally");
            assert!(rep.errors.is_empty(), "{}", rep.errors.join(","));
            assert_eq!(local.read("books/b2/book.json").as_deref(), Some(&b"remote-only"[..]));
            // second sync is a no-op (converged)
            let mut local2 = LocalFsStore::new(&root);
            let rep2 = sync_two_way(&mut local2, &mut remote, "");
            assert_eq!((rep2.pushed, rep2.pulled, rep2.conflicts.len()), (0, 0, 0));
        }
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn sync_reports_unavailable_provider() {
        let root = temp_root("sync-unavail");
        let mut local = LocalFsStore::new(&root);
        local.write("a.json", b"1").unwrap();
        let mut remote = NullRemote;
        let rep = sync_two_way(&mut local, &mut remote, "");
        assert_eq!(rep.pushed, 0);
        assert_eq!(rep.errors.len(), 1);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn config_validate_gates_each_kind() {
        let mut c = ProviderConfig::blank(ProviderKind::WebDav);
        assert!(c.validate().is_err());
        c.url = "https://x".into();
        assert!(c.validate().is_ok());
        let mut d = ProviderConfig::blank(ProviderKind::GoogleDrive);
        assert!(d.validate().is_err());
        d.token = "t".into();
        assert!(d.validate().is_ok());
        assert!(ProviderConfig::blank(ProviderKind::Local).validate().is_ok());
        assert!(ProviderConfig::blank(ProviderKind::ICloud).validate().is_ok());
    }

    #[test]
    fn basic_auth_matches_known_vector() {
        assert_eq!(basic_auth("user", "pass"), "dXNlcjpwYXNz");
        assert_eq!(basic_auth("al", "addin"), "YWw6YWRkaW4=");
    }
    /// Nextcloud-style fake: 207 multistatus with path-only, uppercase-
    /// namespace hrefs and percent-encoding (BUG-R3-02 regression).
    #[derive(Default)]
    struct FakeDavPathOnly {
        files: Mutex<HashMap<String, Vec<u8>>>,
        auths: std::sync::Arc<Mutex<Vec<String>>>,
    }

    impl Transport for FakeDavPathOnly {
        fn send(&self, req: &HttpRequest) -> Result<HttpResponse, String> {
            self.auths.lock().unwrap().push(
                req.headers
                    .iter()
                    .find(|(k, _)| k == "Authorization")
                    .map(|(_, v)| v.clone())
                    .unwrap_or_default(),
            );
            // store-relative: strip host AND the mounted base path, the way
            // a server returns path-only hrefs under its export base.
            let rel = req
                .url
                .trim_start_matches("https://cloud.example.com/remote.php/dav/files/u/gpen")
                .trim_matches('/')
                .to_string();
            match req.method.as_str() {
                "PUT" => {
                    self.files
                        .lock()
                        .unwrap()
                        .insert(rel, req.body.clone());
                    Ok(HttpResponse { status: 201, body: Vec::new() })
                }
                "GET" => {
                    let f = self.files.lock().unwrap();
                    match f.get(&rel) {
                        Some(b) => Ok(HttpResponse { status: 200, body: b.clone() }),
                        None => Ok(HttpResponse { status: 404, body: Vec::new() }),
                    }
                }
                "DELETE" => {
                    self.files.lock().unwrap().remove(&rel);
                    Ok(HttpResponse { status: 204, body: Vec::new() })
                }
                "MKCOL" => Ok(HttpResponse { status: 201, body: Vec::new() }),
                "PROPFIND" => {
                    let prefix =
                        if rel.is_empty() { String::new() } else { format!("{rel}/") };
                    let f = self.files.lock().unwrap();
                    let mut xml = String::from("<d:multistatus xmlns:d=\"DAV:\">");
                    xml.push_str(
                        "<d:response><D:href>/remote.php/dav/files/u/gpen/</D:href></d:response>",
                    );
                    let mut kids: Vec<String> = Vec::new();
                    for key in f.keys() {
                        let rest = key.strip_prefix(&prefix).unwrap_or("");
                        if rest.is_empty() {
                            continue;
                        }
                        let first = rest.split('/').next().unwrap_or("");
                        if rest.contains('/') {
                            kids.push(format!("/remote.php/dav/files/u/gpen/{prefix}{first}/"));
                        } else {
                            kids.push(format!(
                                "/remote.php/dav/files/u/gpen/{prefix}{}",
                                rest.replace(' ', "%20")
                            ));
                        }
                    }
                    kids.sort();
                    kids.dedup();
                    for k in kids {
                        xml.push_str(&format!("<d:response><D:href>{k}</D:href></d:response>"));
                    }
                    xml.push_str("</d:multistatus>");
                    Ok(HttpResponse { status: 207, body: xml.into_bytes() })
                }
                _ => Ok(HttpResponse { status: 501, body: Vec::new() }),
            }
        }
    }

    #[test]
    fn webdav_path_only_uppercase_hrefs_and_basic_scheme() {
        let fake = FakeDavPathOnly::default();
        let auths = fake.auths.clone();
        let mut s = WebDavStore::new(
            "https://cloud.example.com/remote.php/dav/files/u/gpen/".into(),
            "alice".into(),
            "secret".into(),
            Box::new(fake),
        );
        s.write("books/a b/book.json", b"{}").unwrap();
        {
            let auths = auths.lock().unwrap();
            assert!(!auths.is_empty());
            assert!(
                auths.iter().all(|a| a.starts_with("Basic ")),
                "RFC 7617 scheme prefix required: {auths:?}"
            );
        }
        assert_eq!(s.list(""), vec!["books/a b/book.json"]);
        assert_eq!(s.read("books/a b/book.json").as_deref(), Some(&b"{}"[..]));
    }

    #[test]
    fn sftp_root_endpoint_preserves_relative_paths() {
        let cfg = ProviderConfig {
            url: "sftp://example.test/".into(),
            ..ProviderConfig::blank(ProviderKind::Sftp)
        };
        let store = SftpStore::new(&cfg);
        assert_eq!(store.full_path("books/a/book.json").unwrap(), "/books/a/book.json");
        assert_eq!(store.full_path("").unwrap(), "/");
    }

    #[test]
    fn remote_paths_reject_traversal_and_url_tricks() {
        for valid in ["", "books/a/book.json", ".books/b/docs/x/tiles/0,0.png", "dir/"] {
            assert!(safe_remote_path(valid), "valid path rejected: {valid}");
        }
        for invalid in [
            "../x", "/absolute", "a/../b", "a//b", "a/%2e%2e/b", "a\\b",
            "a?query", "a#fragment", ".",
        ] {
            assert!(!safe_remote_path(invalid), "unsafe path accepted: {invalid}");
        }
    }

    #[test]
    fn validate_enforces_https_and_safe_folder_ids() {
        let mut c = ProviderConfig::blank(ProviderKind::WebDav);
        c.url = "http://cloud.example.com/dav".into();
        assert!(c.validate().is_err(), "cleartext basic auth on public host");
        c.url = "dav://cloud.example.com/dav".into();
        assert!(c.validate().is_err(), "dav:// cleartext on public host");
        c.url = "http://localhost:8080/dav".into();
        assert!(c.validate().is_ok(), "loopback dev allowed");
        c.url = "dav://192.168.1.203:30035".into();
        assert!(c.validate().is_ok(), "private LAN dav:// allowed");
        c.url = "http://10.0.0.5:8080/dav".into();
        assert!(c.validate().is_ok(), "private LAN http:// allowed");
        c.url = "davs://nas.example/dav".into();
        assert!(c.validate().is_ok(), "davs:// maps to https://");
        c.url = "https://x.example/dav".into();
        assert!(c.validate().is_ok());
        c.url = "http://nas.home/dav".into();
        assert!(c.validate().is_err(), "hostname suffix is not LAN proof");
        c.url = "https://user:pass@cloud.example/dav".into();
        assert!(c.validate().is_err(), "URL userinfo is forbidden");
        assert_eq!(c.sanitized_url(), "https://cloud.example/dav");
        c.url = "ftp://x.example".into();
        assert!(c.validate().is_err(), "scheme required");
        let mut d = ProviderConfig::blank(ProviderKind::GoogleDrive);
        d.token = "t".into();
        d.folder = "abc' or true or '1'='1".into();
        assert!(d.validate().is_err(), "q-filter injection");
        d.folder = "1AbC_-x".into();
        assert!(d.validate().is_ok());
        d.folder = String::new();
        assert!(d.validate().is_ok(), "empty means app root");
    }    /// Drive fake that splits its listing across two pages.
    #[derive(Default)]
    struct PaginatedDrive {
        files: Mutex<HashMap<String, (String, Vec<u8>)>>,
        next: Mutex<u32>,
    }

    impl Transport for PaginatedDrive {
        fn send(&self, req: &HttpRequest) -> Result<HttpResponse, String> {
            let url = req.url.as_str();
            if url.contains("/drive/v3/files?") && req.method == "GET" {
                let f = self.files.lock().unwrap();
                let names: Vec<String> = f.keys().cloned().collect();
                let second = url.contains("pageToken=");
                let half = names.len() / 2 + names.len() % 2;
                let (page, token) = if second {
                    (&names[half.min(names.len())..], None)
                } else {
                    (&names[..half.min(names.len())], Some("tok1"))
                };
                let files: Vec<serde_json::Value> = page
                    .iter()
                    .map(|n| {
                        let (id, _) = &f[n];
                        serde_json::json!({ "id": id, "name": n })
                    })
                    .collect();
                let mut v = serde_json::json!({ "files": files });
                if let Some(t) = token {
                    v["nextPageToken"] = serde_json::json!(t);
                }
                return Ok(HttpResponse {
                    status: 200,
                    body: v.to_string().into_bytes(),
                });
            }
            if url.contains("uploadType=multipart") && req.method == "POST" {
                let text = String::from_utf8_lossy(&req.body).into_owned();
                let name = text
                    .split("\"name\":\"")
                    .nth(1)
                    .and_then(|s| s.split('"').next())
                    .unwrap_or("x")
                    .to_string();
                let id = {
                    let mut n = self.next.lock().unwrap();
                    *n += 1;
                    format!("id{n}")
                };
                let resp_id = id.clone();
                self.files
                    .lock()
                    .unwrap()
                    .insert(name, (id, req.body.clone()));
                return Ok(HttpResponse {
                    status: 200,
                    body: format!("{{\"id\":\"{resp_id}\"}}").into_bytes(),
                });
            }
            if url.contains("?alt=media") && req.method == "GET" {
                let f = self.files.lock().unwrap();
                let id = url
                    .split("/files/")
                    .nth(1)
                    .and_then(|s| s.split('?').next())
                    .unwrap_or("");
                for (fid, bytes) in f.values() {
                    if fid == id {
                        return Ok(HttpResponse {
                            status: 200,
                            body: bytes.clone(),
                        });
                    }
                }
                return Ok(HttpResponse { status: 404, body: Vec::new() });
            }
            Ok(HttpResponse { status: 501, body: Vec::new() })
        }
    }

    #[test]
    fn drive_paginates_listings_and_honors_segment_boundaries() {
        let t = Box::new(PaginatedDrive::default());
        let mut s = DriveStore::new("tok".into(), String::new(), t);
        s.write("books/b1/a.json", b"1").unwrap();
        s.write("books/b10/b.json", b"2").unwrap();
        s.write("books/b1/c.json", b"3").unwrap();
        assert_eq!(
            s.list(""),
            vec!["books/b1/a.json", "books/b1/c.json", "books/b10/b.json"],
            "all pages fetched"
        );
        assert_eq!(
            s.list("books/b1"),
            vec!["books/b1/a.json", "books/b1/c.json"],
            "segment boundary: b1 must not match b10"
        );
    }

    #[test]
    fn drive_tilde_encoding_is_injective() {
        let t = Box::new(FakeDrive::default());
        let mut s = DriveStore::new("tok".into(), "f".into(), t);
        s.write("books/a~b/c.json", b"x").unwrap();
        s.write("books/a/b~c.json", b"y").unwrap();
        assert_eq!(s.read("books/a~b/c.json").as_deref(), Some(&b"x"[..]));
        assert_eq!(s.read("books/a/b~c.json").as_deref(), Some(&b"y"[..]));
        assert_eq!(
            s.list(""),
            vec!["books/a/b~c.json", "books/a~b/c.json"]
        );
    }

    #[test]
    fn is_sync_excluded_covers_secrets_and_temp() {
        assert!(is_sync_excluded("settings/providers.json"));
        assert!(is_sync_excluded("docs/b--p/.hidden"));
        assert!(is_sync_excluded("a.gpen-tmp-1.json"));
        assert!(is_sync_excluded("x.tmp"));
        assert!(!is_sync_excluded("books/b1/book.json"));
    }

    #[test]
    fn sync_never_pushes_credential_files() {
        let root = temp_root("sync-deny");
        let mut local = LocalFsStore::new(&root);
        local.write("books/b1/book.json", b"{}").unwrap();
        local
            .write("settings/providers.json", b"{\"pass\":\"secret\"}")
            .unwrap();
        let t = Box::new(FakeDav::default());
        let mut remote = dav("https://x/dav", t);
        let rep = sync_two_way(&mut local, &mut remote, "");
        assert_eq!(rep.pushed, 1);
        assert!(remote.read("settings/providers.json").is_none());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn webdav_root_url_strip_base_collection_tag_and_connection_test() {
        // Simulates a root LAN NAS URL (`dav://192.168.1.203:30035`) returning
        // path-only hrefs where directories use `<D:collection/>` without
        // trailing slashes AND contains an unrelated `/Movies` folder.
        struct RootNasDav {
            status: u16,
            files: Mutex<HashMap<String, Vec<u8>>>,
        }
        impl Transport for RootNasDav {
            fn send(&self, req: &HttpRequest) -> Result<HttpResponse, String> {
                if self.status != 207 {
                    return Ok(HttpResponse {
                        status: self.status,
                        body: Vec::new(),
                    });
                }
                let rel = req
                    .url
                    .trim_start_matches("http://192.168.1.203:30035")
                    .trim_matches('/')
                    .to_string();
                match req.method.as_str() {
                    "PUT" => {
                        self.files
                            .lock()
                            .unwrap()
                            .insert(rel, req.body.clone());
                        Ok(HttpResponse { status: 201, body: Vec::new() })
                    }
                    "GET" => match self.files.lock().unwrap().get(&rel) {
                        Some(b) => Ok(HttpResponse { status: 200, body: b.clone() }),
                        None => Ok(HttpResponse { status: 404, body: Vec::new() }),
                    },
                    "MKCOL" => Ok(HttpResponse { status: 201, body: Vec::new() }),
                    "PROPFIND" => {
                        let depth = req
                            .headers
                            .iter()
                            .find(|(k, _)| k.eq_ignore_ascii_case("depth"))
                            .map(|(_, v)| v.as_str())
                            .unwrap_or("1");
                        if depth == "0" {
                            return Ok(HttpResponse {
                                status: 207,
                                body: b"<D:multistatus xmlns:D=\"DAV:\"><D:response><D:href>/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response></D:multistatus>".to_vec(),
                            });
                        }
                        if rel.is_empty() {
                            // Root contains Sketchist's `books` (no trailing slash,
                            // marked via `<D:collection/>`) AND unrelated `Movies`.
                            let xml = "<D:multistatus xmlns:D=\"DAV:\">\
                                <D:response><D:href>/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>\
                                <D:response><D:href>/books</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>\
                                <D:response><D:href>/Movies</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>\
                                </D:multistatus>";
                            return Ok(HttpResponse { status: 207, body: xml.into() });
                        }
                        if rel == "books" {
                            let xml = "<D:multistatus xmlns:D=\"DAV:\">\
                                <D:response><D:href>/books</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>\
                                <D:response><D:href>/books/b1.json</D:href><D:propstat><D:prop><D:resourcetype/></D:prop></D:propstat></D:response>\
                                </D:multistatus>";
                            return Ok(HttpResponse { status: 207, body: xml.into() });
                        }
                        if rel == "Movies" {
                            panic!("sync must never crawl unrelated NAS root folder /Movies");
                        }
                        Ok(HttpResponse { status: 404, body: Vec::new() })
                    }
                    _ => Ok(HttpResponse { status: 501, body: Vec::new() }),
                }
            }
        }

        // Auth failure fails fast on test_connection and sync_two_way without hanging.
        let mut bad = WebDavStore::new(
            "dav://192.168.1.203:30035".into(),
            "u".into(),
            "wrong".into(),
            Box::new(RootNasDav {
                status: 401,
                files: Mutex::default(),
            }),
        );
        let err = bad.test_connection().unwrap_err();
        assert!(err.contains("401"), "expected 401 message: {err}");
        assert!(!bad.take_trace().is_empty(), "trace must record failed probe");

        // Good root NAS URL: test_connection passes, list_for_sync finds /books/b1.json
        // without crawling /Movies, and single-file export push uploads only that file.
        let mut files = HashMap::new();
        files.insert("books/b1.json".into(), b"remote-book".to_vec());
        let mut good = WebDavStore::new(
            "dav://192.168.1.203:30035".into(),
            "u".into(),
            "ok".into(),
            Box::new(RootNasDav {
                status: 207,
                files: Mutex::new(files),
            }),
        );
        assert!(good.test_connection().is_ok());
        let root = temp_root("root-nas");
        let mut local = LocalFsStore::new(&root);
        local.write("exports/b1-p1.png", b"png-bytes").unwrap();
        let exp_rep = sync_two_way(&mut local, &mut good, "exports/b1-p1.png");
        assert_eq!(exp_rep.pushed, 1);
        assert!(exp_rep.errors.is_empty(), "{:?}", exp_rep.errors);
        assert!(!exp_rep.trace.is_empty());

        let full_rep = sync_two_way(&mut local, &mut good, "");
        assert_eq!(full_rep.pulled, 1, "books/b1.json pulled from root URL");
        assert_eq!(
            local.read("books/b1.json").as_deref(),
            Some(&b"remote-book"[..])
        );
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn webdav_readonly_root_suggests_subfolders_and_surfaces_mkcol_403() {
        // Simulates a TrueNAS-style read-only WebDAV root `/` listing shares
        // (`/comics`, `/backups`) where MKCOL/PUT at `/` returns 403.
        struct ReadOnlyRootDav;
        impl Transport for ReadOnlyRootDav {
            fn send(&self, req: &HttpRequest) -> Result<HttpResponse, String> {
                match req.method.as_str() {
                    "PROPFIND" if req.url == "http://192.168.1.203:30035/" => {
                        let xml = "<D:multistatus xmlns:D=\"DAV:\">\
                            <D:response><D:href>/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>\
                            <D:response><D:href>/comics/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>\
                            <D:response><D:href>/backups/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>\
                            </D:multistatus>";
                        Ok(HttpResponse { status: 207, body: xml.into() })
                    }
                    "PROPFIND" => Ok(HttpResponse { status: 404, body: Vec::new() }),
                    "MKCOL" | "PUT" => Ok(HttpResponse {
                        status: 403,
                        body: b"<html><body>403 Forbidden: read-only root</body></html>".to_vec(),
                    }),
                    _ => Ok(HttpResponse { status: 405, body: Vec::new() }),
                }
            }
        }

        let mut store = WebDavStore::new(
            "dav://192.168.1.203:30035".into(),
            "u".into(),
            "p".into(),
            Box::new(ReadOnlyRootDav),
        );
        let err = store.test_write_access().unwrap_err();
        assert!(err.contains("403"), "expected 403: {err}");
        assert!(err.contains("comics"), "must list discovered subfolders: {err}");
        assert!(err.contains("backups"), "must list discovered subfolders: {err}");
        let trace = store.take_trace();
        assert!(
            trace.iter().any(|l| l.contains("read-only root")),
            "trace must include sanitized error body snippet: {trace:?}"
        );

        let write_err = store.write("exports/p1.pdf", b"%PDF").unwrap_err();
        assert!(
            write_err.contains("403") && write_err.contains("exports/"),
            "MKCOL 403 must fail fast instead of falling through to PUT 409: {write_err}"
        );
    }

    #[test]
    fn webdav_mkcol_301_to_trailing_slash_means_folder_already_exists() {
        // Apache mod_dav / mod_dir returns 301 -> .../exports/ when MKCOL is
        // called on an already-existing directory without trailing slash.
        struct ApacheExistingDirDav {
            puts: Mutex<Vec<String>>,
        }
        impl Transport for ApacheExistingDirDav {
            fn send(&self, req: &HttpRequest) -> Result<HttpResponse, String> {
                match req.method.as_str() {
                    "MKCOL" => Err(format!(
                        "Server redirected (HTTP 301) to {}/ — update the endpoint URL",
                        req.url
                    )),
                    "PUT" => {
                        self.puts.lock().unwrap().push(req.url.clone());
                        Ok(HttpResponse { status: 201, body: Vec::new() })
                    }
                    _ => Ok(HttpResponse { status: 207, body: Vec::new() }),
                }
            }
        }
        let mut store = WebDavStore::new(
            "dav://192.168.1.203:30035/gutterpen".into(),
            "u".into(),
            "p".into(),
            Box::new(ApacheExistingDirDav {
                puts: Mutex::default(),
            }),
        );
        store
            .write("exports/book-1-p1.png", b"png")
            .expect("301 -> dir/ on MKCOL must proceed directly to PUT");
    }
}
