//! gpen-storage `providers` — remote storage backends + sync (M7b).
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
pub const MAX_HTTP_RESPONSE_BYTES: usize = 32 * 1024 * 1024;

fn http_client() -> &'static reqwest::blocking::Client {
    static CLIENT: std::sync::OnceLock<reqwest::blocking::Client> =
        std::sync::OnceLock::new();
    CLIENT.get_or_init(|| {
        reqwest::blocking::Client::builder()
            .connect_timeout(std::time::Duration::from_secs(10))
            .timeout(std::time::Duration::from_secs(60))
            .build()
            .expect("reqwest client build")
    })
}

/// Production transport: one shared blocking reqwest client (rustls TLS).
pub struct LiveTransport;

impl Transport for LiveTransport {
    fn send(&self, req: &HttpRequest) -> Result<HttpResponse, String> {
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
        let mut resp = builder.send().map_err(|e| format!("http: {e}"))?;
        let status = resp.status().as_u16();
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
}

impl ProviderKind {
    pub fn label(self) -> &'static str {
        match self {
            ProviderKind::Local => "Local folder",
            ProviderKind::WebDav => "WebDAV",
            ProviderKind::GoogleDrive => "Google Drive",
            ProviderKind::ICloud => "iCloud Drive",
        }
    }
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

/// True for loopback and private RFC-1918 / link-local / mDNS LAN hosts where
/// cleartext `http://` / `dav://` is common (e.g. a home NAS on `192.168.x.x`).
fn is_local_or_lan_host(host: &str) -> bool {
    let h = host.trim_matches(['[', ']']).to_ascii_lowercase();
    if matches!(h.as_str(), "localhost" | "127.0.0.1" | "::1")
        || h.ends_with(".local")
        || h.ends_with(".lan")
        || h.ends_with(".home")
    {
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
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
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

    /// Validation gate before a config can be persisted/used.
    pub fn validate(&self) -> Result<(), String> {
        match self.kind {
            ProviderKind::Local => Ok(()),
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
/// `PageStore`), plus a capability probe for rule-5 fallbacks.
pub trait RemoteStore {
    fn kind(&self) -> ProviderKind;
    fn available(&self) -> bool;
    fn read(&mut self, path: &str) -> Option<Vec<u8>>;
    fn write(&mut self, path: &str, bytes: &[u8]) -> Result<(), String>;
    fn remove(&mut self, path: &str);
    /// Recursive relative paths under `prefix` (empty prefix = everything).
    fn list(&mut self, prefix: &str) -> Vec<String>;
}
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

/// WebDAV: PROPFIND/GET/PUT/DELETE/MKCOL against a base URL.
pub struct WebDavStore {
    base: String,
    auth: String,
    t: Box<dyn Transport>,
    /// PERF-R3-01: parent dirs already MKCOL'd this session (saves 3-4
    /// requests per tile write).
    dirs: std::collections::HashSet<String>,
}

impl WebDavStore {
    pub fn new(base: String, user: String, pass: String, t: Box<dyn Transport>) -> Self {
        Self {
            base: normalize_webdav_url(&base).trim_end_matches('/').to_string(),
            // BUG-R3-02: RFC 7617 scheme prefix; bare base64 401s everywhere.
            auth: format!("Basic {}", basic_auth(&user, &pass)),
            t,
            dirs: std::collections::HashSet::new(),
        }
    }

    fn url(&self, path: &str) -> String {
        format!("{}/{}", self.base, path.trim_start_matches('/'))
    }

    /// BUG-R3-02: real servers return path-only (percent-encoded) hrefs, so
    /// strip either the full base URL or just its path component.
    fn strip_base(&self, href: &str) -> String {
        if let Some(rest) = href.strip_prefix(&self.base) {
            return rest.trim_start_matches('/').to_string();
        }
        if let Some(scheme_end) = self.base.find("://") {
            let after = &self.base[scheme_end + 3..];
            if let Some(slash) = after.find('/') {
                let path = &after[slash..];
                if let Some(rest) = href.strip_prefix(path) {
                    return rest.trim_start_matches('/').to_string();
                }
            }
        }
        String::new()
    }

    fn req(&self, method: &str, path: &str, extra: &[(String, String)], body: Vec<u8>) -> HttpResponse {
        let mut headers = vec![("Authorization".to_string(), self.auth.clone())];
        headers.extend_from_slice(extra);
        let sent = self.t.send(&HttpRequest {
            method: method.into(),
            url: self.url(path),
            headers,
            body,
        });
        sent.unwrap_or(HttpResponse {
            status: 0,
            body: Vec::new(),
        })
    }

    /// MKCOL every missing parent dir (405 = already there, ignore).
    fn mkdirs(&mut self, path: &str) {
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
            self.dirs.insert(cur.clone());
            self.req("MKCOL", &cur, &[], Vec::new());
        }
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
        let r = self.req("GET", path, &[], Vec::new());
        if (200..300).contains(&r.status) {
            Some(r.body)
        } else {
            None
        }
    }
    fn write(&mut self, path: &str, bytes: &[u8]) -> Result<(), String> {
        self.mkdirs(path);
        let r = self.req("PUT", path, &[], bytes.to_vec());
        if (200..300).contains(&r.status) {
            Ok(())
        } else {
            Err(format!("WebDAV PUT {} -> {}", path, r.status))
        }
    }
    fn remove(&mut self, path: &str) {
        let _ = self.req("DELETE", path, &[], Vec::new());
    }
    fn list(&mut self, prefix: &str) -> Vec<String> {
        // Depth:1 walk, recursed client-side (Depth:infinity is not universal).
        let mut out = Vec::new();
        let mut stack = vec![(prefix.trim_matches('/').to_string(), 0usize)];
        let mut visited: std::collections::HashSet<String> =
            std::collections::HashSet::new();
        while let Some((dir, depth)) = stack.pop() {
            // BUG-R3-02 loop protection: visited set + depth ceiling.
            if depth > 16 || !visited.insert(dir.clone()) {
                continue;
            }
            let resp = self.req(
                "PROPFIND",
                &dir,
                &[("Depth".to_string(), "1".to_string())],
                br#"<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype /></d:prop></d:propfind>"#.to_vec(),
            );
            // BUG-R3-02: 207 Multi-Status is success; 401/403/500 bodies must
            // not masquerade as empty directories.
            if !(200..300).contains(&resp.status) {
                continue;
            }
            let xml = String::from_utf8_lossy(&resp.body);
            let own = dir.trim_end_matches('/').to_string();
            for raw_href in href_values(&xml) {
                let raw = href_decode(&raw_href);
                let rel = self.strip_base(&raw);
                if rel.is_empty() {
                    continue;
                }
                // the collection's own href (dir or dir/) must not re-push itself
                if !own.is_empty() && rel.trim_end_matches('/') == own {
                    continue;
                }
                if rel.ends_with('/') {
                    stack.push((rel.trim_end_matches('/').to_string(), depth + 1));
                } else {
                    out.push(rel);
                }
            }
        }
        out.sort();
        out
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
}

impl DriveStore {
    pub fn new(token: String, folder: String, t: Box<dyn Transport>) -> Self {
        Self {
            token,
            folder,
            t,
            cache: None,
        }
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

    fn send(&self, method: &str, url: &str, body: Vec<u8>, ctype: &str) -> HttpResponse {
        let sent = self.t.send(&HttpRequest {
            method: method.into(),
            url: url.into(),
            headers: vec![
                ("Authorization".to_string(), format!("Bearer {}", self.token)),
                ("Content-Type".to_string(), ctype.into()),
            ],
            body,
        });
        sent.unwrap_or(HttpResponse {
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
                break;
            }
            let Ok(v) = serde_json::from_slice::<serde_json::Value>(&resp.body) else {
                break;
            };
            for f in v["files"].as_array().into_iter().flatten() {
                if let (Some(id), Some(name)) = (f["id"].as_str(), f["name"].as_str()) {
                    out.push((id.to_string(), Self::decode(name)));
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
                let mut body: Vec<u8> = format!(
                    "--gpen_boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n{meta}\r\n--gpen_boundary\r\nContent-Type: application/octet-stream\r\n\r\n"
                )
                .into_bytes();
                body.extend_from_slice(bytes);
                body.extend_from_slice(b"\r\n--gpen_boundary--\r\n");
                let resp = self.send(
                    "POST",
                    "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart",
                    body,
                    "multipart/related; boundary=gpen_boundary",
                );
                if (200..300).contains(&resp.status) {
                    // keep the session cache warm so the next sync does not
                    // re-list the folder after every create
                    if let Ok(v) =
                        serde_json::from_slice::<serde_json::Value>(&resp.body)
                    {
                        if let Some(id) = v["id"].as_str() {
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

/// Build the remote store for a config; `Local` yields an unavailable stub
/// (the local root is the source of truth, never "synced" onto itself).
pub fn build_remote(
    cfg: &ProviderConfig,
    t: Box<dyn Transport>,
) -> Box<dyn RemoteStore> {
    match cfg.kind {
        ProviderKind::WebDav => {
            Box::new(WebDavStore::new(cfg.url.clone(), cfg.user.clone(), cfg.pass.clone(), t))
        }
        ProviderKind::GoogleDrive => {
            Box::new(DriveStore::new(cfg.token.clone(), cfg.folder.clone(), t))
        }
        ProviderKind::ICloud => Box::new(ICloudStore {}),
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
}

/// SEC-R3-01: paths that must never enter (or leave) a remote sync —
/// provider credentials, temp/atomic-write leftovers, and hidden files.
pub fn is_sync_excluded(path: &str) -> bool {
    let p = path.to_ascii_lowercase();
    if p.is_empty() {
        return true;
    }
    p.starts_with("settings/")
        || p.contains(".gpen-tmp-")
        || p.ends_with(".tmp")
        || p.split('/').any(|seg| seg.starts_with('.'))
}

/// Two-way sync of a `PageStore` subtree against a remote.
///
/// - push: local files missing or differing on the remote overwrite it; a
///   differing remote version is recorded as a conflict (local wins) so the
///   user sees what got replaced.
/// - pull: remote files missing locally are fetched; existing local files are
///   NEVER overwritten by pull (conflicts surface on push instead).
/// - deletes do not propagate in this slice (documented limitation).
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
    };
    if !remote.available() {
        rep.errors
            .push(format!("{} provider unavailable", remote.kind().label()));
        return rep;
    }
    for path in local.list(prefix) {
        // SEC-R3-01 defense-in-depth: credentials/internal files must never
        // be pushed or pulled even if an older run left them in the root.
        if is_sync_excluded(&path) {
            continue;
        }
        let Some(bytes) = local.read(&path) else { continue };
        match remote.read(&path) {
            None => match remote.write(&path, &bytes) {
                Ok(()) => rep.pushed += 1,
                Err(e) => rep.errors.push(e),
            },
            Some(rb) if rb != bytes => {
                rep.conflicts.push(path.clone());
                match remote.write(&path, &bytes) {
                    Ok(()) => rep.pushed += 1,
                    Err(e) => rep.errors.push(e),
                }
            }
            Some(_) => {}
        }
    }
    for path in remote.list(prefix) {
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
                .trim_start_matches('/')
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
    }}
