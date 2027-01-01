//! Per-book SHA-256 manifest sync engine over `.books/` on a designated remote
//! sync location.
//!
//! Layout on the designated sync host:
//! - `.books/<bookId>/manifest.json` — primary copy manifest (file list with
//!   modification timestamps + SHA-256 digests, plus deterministic `bookSha256`)
//! - `.books/<bookId>/book.json` — raw `BookFile` (metadata, page order, cells,
//!   page setup)
//! - `.books/<bookId>/docs/<bookId>--<pageId>/tiles/*.png` — page raster tiles
//! - `.books/<bookId>/docs/<bookId>--<pageId>/history.json` — persisted undo/redo
//! - `.books/<bookId>/docs/<bookId>--<pageId>--<cellId>/tiles/*.png` — cell rasters
//! - `.books/<bookId>/copies/<copyId>/...` — additional remote copies saved
//!   whenever a force push or force pull encounters differences, so no version
//!   is ever lost.

use std::collections::{BTreeMap, BTreeSet, HashMap};

use serde::{Deserialize, Serialize};

use crate::providers::{safe_remote_path, RemoteStore};
use crate::{read_json, valid_id, write_json, BookFile, LibraryStore, PageStore};

pub const BOOKS_REMOTE_ROOT: &str = ".books";
const SYNC_STATE_PREFIX: &str = "sync-state";

// SEC-PULL-CAP: a malicious or corrupt remote manifest must not make a pull
// buffer unbounded data in memory (download-then-write is deliberate — it
// keeps pulls atomic — so the bounds live here instead). Remote *tiles* are
// small PNGs and `book.json` is tiny; these caps are orders of magnitude
// above any legitimate comic book. Limitation enforced post-read: a single
// huge file is still fully read once before rejection.
pub const MAX_PULL_FILE_BYTES: u64 = 64 * 1024 * 1024;
pub const MAX_PULL_TOTAL_BYTES: u64 = 2 * 1024 * 1024 * 1024;
pub const MAX_PULL_FILES: usize = 250_000;

/// Disk-backed staging for a pull. The manifest is untrusted, so staged paths
/// use the already validated relative paths and a private sync-state prefix.
/// Only paths are retained here; file contents are read one at a time during
/// the commit phase instead of accumulating a whole book in RAM.
struct PullStage {
    prefix: String,
    files: Vec<(String, String)>,
    bytes: u64,
}

impl PullStage {
    fn new(book_id: &str) -> Self {
        use std::sync::atomic::{AtomicU64, Ordering};
        static SEQ: AtomicU64 = AtomicU64::new(0);
        let nonce = now_ms();
        let sequence = SEQ.fetch_add(1, Ordering::Relaxed);
        Self {
            prefix: format!("sync-state/pull-staging/{book_id}-{nonce}-{sequence}"),
            files: Vec::new(),
            bytes: 0,
        }
    }

    fn add(
        &mut self,
        local: &mut dyn PageStore,
        relative_path: &str,
        bytes: &[u8],
    ) -> Result<(), String> {
        let staged = format!("{}/{relative_path}", self.prefix);
        local.write(&staged, bytes)?;
        self.files
            .push((relative_path.to_string(), staged));
        Ok(())
    }

    fn download(
        &mut self,
        local: &mut dyn PageStore,
        remote: &mut dyn RemoteStore,
        src_dir: &str,
        entry: &ManifestFileEntry,
        relative_path: &str,
    ) -> Result<Vec<u8>, String> {
        let result = (|| -> Result<Vec<u8>, String> {
            let Some(bytes) = remote.read(&format!("{src_dir}/{}", entry.path)) else {
                return Err(format!("Failed to download remote file: {}", entry.path));
            };
            let pulled_bytes = bytes.len() as u64;
            if pulled_bytes > MAX_PULL_FILE_BYTES {
                return Err(format!("Remote file exceeds pull size cap: {}", entry.path));
            }
            let next_bytes = self.bytes.saturating_add(pulled_bytes);
            if next_bytes > MAX_PULL_TOTAL_BYTES {
                return Err(format!("Remote pull exceeds total size cap: {}", entry.path));
            }
            if sha256_hex(&bytes) != entry.sha256 {
                return Err(format!("SHA-256 mismatch while downloading {}", entry.path));
            }
            self.add(local, relative_path, &bytes)?;
            self.bytes = next_bytes;
            Ok(bytes)
        })();
        if result.is_err() {
            self.cleanup(local);
        }
        result
    }

    fn cleanup(&self, local: &mut dyn PageStore) {
        for (_, path) in &self.files {
            local.remove(path);
        }
    }
}

/// Pure-Rust FIPS 180-4 SHA-256 returning lowercase 64-char hex.
pub fn sha256_hex(data: &[u8]) -> String {
    const K: [u32; 64] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
        0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
        0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
        0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
        0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
        0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
        0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
        0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ];
    let mut h: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ];
    let bit_len = (data.len() as u64).wrapping_mul(8);
    let mut msg = Vec::with_capacity(data.len() + 72);
    msg.extend_from_slice(data);
    msg.push(0x80);
    while (msg.len() % 64) != 56 {
        msg.push(0);
    }
    msg.extend_from_slice(&bit_len.to_be_bytes());

    for block in msg.as_chunks::<64>().0 {
        let mut w = [0u32; 64];
        for i in 0..16 {
            w[i] = u32::from_be_bytes([
                block[i * 4],
                block[i * 4 + 1],
                block[i * 4 + 2],
                block[i * 4 + 3],
            ]);
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16]
                .wrapping_add(s0)
                .wrapping_add(w[i - 7])
                .wrapping_add(s1);
        }
        let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut hh] = h;
        for i in 0..64 {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let temp1 = hh
                .wrapping_add(s1)
                .wrapping_add(ch)
                .wrapping_add(K[i])
                .wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let temp2 = s0.wrapping_add(maj);

            hh = g;
            g = f;
            f = e;
            e = d.wrapping_add(temp1);
            d = c;
            c = b;
            b = a;
            a = temp1.wrapping_add(temp2);
        }
        h[0] = h[0].wrapping_add(a);
        h[1] = h[1].wrapping_add(b);
        h[2] = h[2].wrapping_add(c);
        h[3] = h[3].wrapping_add(d);
        h[4] = h[4].wrapping_add(e);
        h[5] = h[5].wrapping_add(f);
        h[6] = h[6].wrapping_add(g);
        h[7] = h[7].wrapping_add(hh);
    }

    let mut out = String::with_capacity(64);
    for word in h {
        use std::fmt::Write;
        let _ = write!(&mut out, "{word:08x}");
    }
    out
}

fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

/// One file inside a book bundle manifest.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ManifestFileEntry {
    /// Bundle-relative path (`"book.json"` or `"docs/<bookId>--..."`).
    pub path: String,
    /// Lowercase 64-char SHA-256 hex digest of the raw file bytes.
    pub sha256: String,
    /// Last modification time in Unix epoch milliseconds.
    pub modified_ms: u64,
    pub size: u64,
}

/// Complete manifest for a book (or one of its remote backup copies).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BookManifest {
    pub version: u32,
    pub book_id: String,
    pub title: String,
    pub page_count: usize,
    pub updated_at: String,
    pub modified_ms: u64,
    /// Deterministic SHA-256 over the sorted `(path, sha256)` entries.
    pub book_sha256: String,
    #[serde(default)]
    pub copy_id: Option<String>,
    #[serde(default)]
    pub copy_label: Option<String>,
    pub files: Vec<ManifestFileEntry>,
}

impl BookManifest {
    pub fn compute_book_sha(files: &[ManifestFileEntry]) -> String {
        let mut sorted: Vec<&ManifestFileEntry> = files.iter().collect();
        sorted.sort_by(|a, b| a.path.cmp(&b.path));
        let mut buf = String::new();
        for f in sorted {
            buf.push_str(&f.path);
            buf.push(':');
            buf.push_str(&f.sha256);
            buf.push('\n');
        }
        sha256_hex(buf.as_bytes())
    }

    pub fn file_map(&self) -> HashMap<&str, &ManifestFileEntry> {
        self.files.iter().map(|f| (f.path.as_str(), f)).collect()
    }
}

/// Local baseline recorded after a clean push or pull.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SyncBaseline {
    book_id: String,
    synced_sha256: String,
    synced_at_ms: u64,
}

fn sync_state_path(book_id: &str) -> String {
    format!("{SYNC_STATE_PREFIX}/{book_id}.json")
}

fn read_baseline(local: &dyn PageStore, book_id: &str) -> Option<SyncBaseline> {
    read_json::<SyncBaseline>(local, &sync_state_path(book_id))
}

fn write_baseline(local: &mut dyn PageStore, book_id: &str, sha: &str) {
    let b = SyncBaseline {
        book_id: book_id.to_string(),
        synced_sha256: sha.to_string(),
        synced_at_ms: now_ms(),
    };
    let _ = write_json(local, &sync_state_path(book_id), &b);
}

fn remove_baseline(local: &mut dyn PageStore, book_id: &str) {
    local.remove(&sync_state_path(book_id));
}

/// Map a bundle-relative path (`book.json` or `docs/...`) to a local store path.
fn bundle_to_local_path(book_id: &str, rel: &str) -> Option<String> {
    if rel == "book.json" {
        return Some(format!("books/{book_id}/book.json"));
    }
    if rel.starts_with(&format!("docs/{book_id}--"))
        && !rel.contains("..")
        && !rel.starts_with('/')
    {
        return Some(rel.to_string());
    }
    None
}

/// Build the live manifest for a local book from its `book.json` and all
/// associated `docs/<bookId>--*` files (page tiles, cell rasters, and
/// `history.json` undo/redo files).
pub fn build_local_manifest(local: &dyn PageStore, book_id: &str) -> Option<BookManifest> {
    if !valid_id(book_id) {
        return None;
    }
    let book_file_path = format!("books/{book_id}/book.json");
    let book_bytes = local.read(&book_file_path)?;
    let parsed: BookFile = serde_json::from_slice(&book_bytes).ok()?;
    let meta_ms = parsed.meta.updated_at.parse::<u64>().unwrap_or(0);
    let book_mtime = local.modified_ms(&book_file_path).unwrap_or(meta_ms);

    let mut files = vec![ManifestFileEntry {
        path: "book.json".to_string(),
        sha256: sha256_hex(&book_bytes),
        modified_ms: book_mtime,
        size: book_bytes.len() as u64,
    }];
    let mut max_ms = book_mtime.max(meta_ms);

    let doc_prefix = format!("docs/{book_id}--");
    let mut doc_paths: Vec<String> = local
        .list("docs")
        .into_iter()
        .filter(|p| p.starts_with(&doc_prefix))
        .collect();
    doc_paths.sort();
    doc_paths.dedup();
    for p in doc_paths {
        let Some(bytes) = local.read(&p) else {
            continue;
        };
        let mtime = local.modified_ms(&p).unwrap_or(meta_ms);
        max_ms = max_ms.max(mtime);
        files.push(ManifestFileEntry {
            path: p,
            sha256: sha256_hex(&bytes),
            modified_ms: mtime,
            size: bytes.len() as u64,
        });
    }
    files.sort_by(|a, b| a.path.cmp(&b.path));
    let book_sha256 = BookManifest::compute_book_sha(&files);

    Some(BookManifest {
        version: 1,
        book_id: book_id.to_string(),
        title: parsed.meta.title,
        page_count: parsed.page_order.len(),
        updated_at: parsed.meta.updated_at,
        modified_ms: max_ms,
        book_sha256,
        copy_id: None,
        copy_label: None,
        files,
    })
}

/// Sync state of one book between local storage and the designated sync host.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BookSyncState {
    InSync,
    LocalOnly,
    RemoteOnly,
    LocalNewer,
    RemoteNewer,
    Diverged,
}

impl BookSyncState {
    pub fn as_str(self) -> &'static str {
        match self {
            BookSyncState::InSync => "inSync",
            BookSyncState::LocalOnly => "localOnly",
            BookSyncState::RemoteOnly => "remoteOnly",
            BookSyncState::LocalNewer => "localNewer",
            BookSyncState::RemoteNewer => "remoteNewer",
            BookSyncState::Diverged => "diverged",
        }
    }
}

/// Summary of one copy of a book stored on the remote sync host (either the
/// primary copy with `copy_id = ""`, or an additional backup copy under
/// `.books/<bookId>/copies/<copyId>/`).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteCopyInfo {
    /// Empty string for the primary copy; non-empty id for additional copies.
    pub copy_id: String,
    pub is_primary: bool,
    pub label: String,
    pub title: String,
    pub page_count: usize,
    pub updated_at: String,
    pub modified_ms: u64,
    pub book_sha256: String,
}

/// One row in the Home page Book Sync dialog.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BookSyncEntry {
    pub book_id: String,
    pub title: String,
    pub local_exists: bool,
    pub local_page_count: usize,
    pub local_updated_at: String,
    pub local_modified_ms: u64,
    pub local_sha256: String,
    pub remote_exists: bool,
    pub remote_page_count: usize,
    pub remote_updated_at: String,
    pub remote_modified_ms: u64,
    pub remote_sha256: String,
    pub status: BookSyncState,
    pub changed_files: usize,
    pub remote_copies: Vec<RemoteCopyInfo>,
}

/// Result of a push / pull / offload / delete-remote-copies action.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BookSyncActionReport {
    pub ok: bool,
    pub book_id: String,
    pub created_book_id: Option<String>,
    pub saved_remote_copy_id: Option<String>,
    pub files_transferred: usize,
    pub message: String,
    pub errors: Vec<String>,
    pub trace: Vec<String>,
}

fn remote_book_dir(book_id: &str) -> String {
    format!("{BOOKS_REMOTE_ROOT}/{book_id}")
}

fn remote_copy_dir(book_id: &str, copy_id: &str) -> String {
    if copy_id.is_empty() || copy_id == "primary" {
        remote_book_dir(book_id)
    } else {
        format!("{BOOKS_REMOTE_ROOT}/{book_id}/copies/{copy_id}")
    }
}

fn read_remote_manifest(remote: &mut dyn RemoteStore, dir: &str) -> Option<BookManifest> {
    let raw = remote.read(&format!("{dir}/manifest.json"))?;
    if raw.len() as u64 > MAX_PULL_FILE_BYTES {
        return None; // absurd manifest — treat as missing, never parse
    }
    let manifest: BookManifest = match serde_json::from_slice(&raw) {
        Ok(manifest) => manifest,
        Err(_) => return None,
    };
    if !valid_id(&manifest.book_id) || manifest.files.len() > MAX_PULL_FILES {
        return None;
    }
    let doc_prefix = format!("docs/{}--", manifest.book_id);
    let mut seen = BTreeSet::new();
    for f in &manifest.files {
        if f.path.is_empty()
            || !safe_remote_path(&f.path)
            || (f.path != "book.json" && !f.path.starts_with(&doc_prefix))
            || !seen.insert(f.path.as_str())
        {
            return None;
        }
    }
    if manifest.book_sha256 != BookManifest::compute_book_sha(&manifest.files) {
        return None;
    }
    // Verify the manifest's book_id matches the directory it was read from.
    let expected_prefix = format!("{}/", remote_book_dir(&manifest.book_id));
    if dir != remote_book_dir(&manifest.book_id) && !dir.starts_with(&expected_prefix) {
        return None;
    }
    Some(manifest)
}

fn count_changed_files(a: &BookManifest, b: &BookManifest) -> usize {
    let am = a.file_map();
    let bm = b.file_map();
    let mut keys: BTreeSet<&str> = BTreeSet::new();
    keys.extend(am.keys().copied());
    keys.extend(bm.keys().copied());
    keys.into_iter()
        .filter(|k| {
            am.get(k).map(|e| e.sha256.as_str()) != bm.get(k).map(|e| e.sha256.as_str())
        })
        .count()
}

/// Read the primary manifest + all additional remote copies for `book_id`.
pub fn inspect_remote_copies(
    remote: &mut dyn RemoteStore,
    book_id: &str,
) -> (Option<BookManifest>, Vec<RemoteCopyInfo>) {
    if !valid_id(book_id) {
        return (None, Vec::new());
    }
    let primary_dir = remote_book_dir(book_id);
    let primary = read_remote_manifest(remote, &primary_dir);
    let mut copies = Vec::new();
    if let Some(m) = &primary {
        copies.push(RemoteCopyInfo {
            copy_id: String::new(),
            is_primary: true,
            label: "Primary".to_string(),
            title: m.title.clone(),
            page_count: m.page_count,
            updated_at: m.updated_at.clone(),
            modified_ms: m.modified_ms,
            book_sha256: m.book_sha256.clone(),
        });
    }

    let copies_dir = format!("{primary_dir}/copies");
    let mut extra: Vec<RemoteCopyInfo> = Vec::new();
    for (child, is_dir) in remote.list_dir(&copies_dir) {
        if !is_dir || !valid_id(&child) {
            continue;
        }
        if let Some(cm) = read_remote_manifest(remote, &format!("{copies_dir}/{child}")) {
            extra.push(RemoteCopyInfo {
                copy_id: child.clone(),
                is_primary: false,
                label: cm
                    .copy_label
                    .clone()
                    .filter(|s| !s.trim().is_empty())
                    .unwrap_or_else(|| child.clone()),
                title: cm.title,
                page_count: cm.page_count,
                updated_at: cm.updated_at,
                modified_ms: cm.modified_ms,
                book_sha256: cm.book_sha256,
            });
        }
    }
    // Newest backup copies first.
    extra.sort_by(|a, b| b.modified_ms.cmp(&a.modified_ms).then(b.copy_id.cmp(&a.copy_id)));
    copies.extend(extra);
    (primary, copies)
}

/// List all remote copies of a single book (used by the Delete book dialog).
pub fn list_remote_copies(
    remote: &mut dyn RemoteStore,
    book_id: &str,
) -> Result<(Vec<RemoteCopyInfo>, Vec<String>), String> {
    if !valid_id(book_id) {
        return Err("invalid book id".into());
    }
    if !remote.available() {
        return Err(format!("{} provider unavailable", remote.kind().label()));
    }
    remote.test_connection()?;
    let (_, copies) = inspect_remote_copies(remote, book_id);
    Ok((copies, remote.take_trace()))
}

/// Ensure `.books/` exists on the designated sync location.
pub fn ensure_books_root(remote: &mut dyn RemoteStore) -> Result<Vec<String>, String> {
    if !remote.available() {
        return Err(format!("{} provider unavailable", remote.kind().label()));
    }
    remote.ensure_dir(BOOKS_REMOTE_ROOT)?;
    Ok(remote.take_trace())
}

/// Compare all local books and all books in `.books/` on the remote sync host.
pub fn list_book_sync_status(
    local: &mut dyn PageStore,
    remote: &mut dyn RemoteStore,
) -> Result<(Vec<BookSyncEntry>, Vec<String>), String> {
    if !remote.available() {
        return Err(format!("{} provider unavailable", remote.kind().label()));
    }
    remote.test_connection()?;
    remote.ensure_dir(BOOKS_REMOTE_ROOT)?;

    let local_books = LibraryStore::new(local).list_books();
    let mut local_manifests: BTreeMap<String, BookManifest> = BTreeMap::new();
    for b in &local_books {
        if let Some(m) = build_local_manifest(local, &b.id) {
            local_manifests.insert(b.id.clone(), m);
        }
    }

    let mut all_ids: BTreeSet<String> = local_manifests.keys().cloned().collect();
    for (child, is_dir) in remote.list_dir(BOOKS_REMOTE_ROOT) {
        if is_dir && valid_id(&child) {
            all_ids.insert(child);
        }
    }

    let mut entries = Vec::new();
    for book_id in all_ids {
        let loc = local_manifests.get(&book_id);
        let (rem_primary, remote_copies) = inspect_remote_copies(remote, &book_id);
        // Skip empty phantom remote directories that have neither local nor remote copies.
        if loc.is_none() && remote_copies.is_empty() {
            continue;
        }
        let baseline = read_baseline(local, &book_id);
        let (status, changed_files) = match (loc, &rem_primary) {
            (Some(l), None) => {
                if remote_copies.is_empty() {
                    (BookSyncState::LocalOnly, l.files.len())
                } else {
                    (BookSyncState::Diverged, l.files.len())
                }
            }
            (None, Some(r)) => (BookSyncState::RemoteOnly, r.files.len()),
            (None, None) => (BookSyncState::RemoteOnly, 0),
            (Some(l), Some(r)) => {
                if l.book_sha256 == r.book_sha256 {
                    (BookSyncState::InSync, 0)
                } else {
                    let changed = count_changed_files(l, r);
                    let base_sha = baseline.as_ref().map(|b| b.synced_sha256.as_str());
                    if base_sha == Some(r.book_sha256.as_str()) {
                        (BookSyncState::LocalNewer, changed)
                    } else if base_sha == Some(l.book_sha256.as_str()) {
                        (BookSyncState::RemoteNewer, changed)
                    } else {
                        (BookSyncState::Diverged, changed)
                    }
                }
            }
        };

        let title = loc
            .map(|m| m.title.clone())
            .or_else(|| rem_primary.as_ref().map(|m| m.title.clone()))
            .or_else(|| remote_copies.first().map(|c| c.title.clone()))
            .unwrap_or_else(|| book_id.clone());

        entries.push(BookSyncEntry {
            book_id,
            title,
            local_exists: loc.is_some(),
            local_page_count: loc.map(|m| m.page_count).unwrap_or(0),
            local_updated_at: loc.map(|m| m.updated_at.clone()).unwrap_or_default(),
            local_modified_ms: loc.map(|m| m.modified_ms).unwrap_or(0),
            local_sha256: loc.map(|m| m.book_sha256.clone()).unwrap_or_default(),
            remote_exists: !remote_copies.is_empty(),
            remote_page_count: rem_primary
                .as_ref()
                .map(|m| m.page_count)
                .or_else(|| remote_copies.first().map(|c| c.page_count))
                .unwrap_or(0),
            remote_updated_at: rem_primary
                .as_ref()
                .map(|m| m.updated_at.clone())
                .or_else(|| remote_copies.first().map(|c| c.updated_at.clone()))
                .unwrap_or_default(),
            remote_modified_ms: rem_primary
                .as_ref()
                .map(|m| m.modified_ms)
                .or_else(|| remote_copies.first().map(|c| c.modified_ms))
                .unwrap_or(0),
            remote_sha256: rem_primary
                .as_ref()
                .map(|m| m.book_sha256.clone())
                .unwrap_or_default(),
            status,
            changed_files,
            remote_copies,
        });
    }

    entries.sort_by(|a, b| {
        let am = a.local_modified_ms.max(a.remote_modified_ms);
        let bm = b.local_modified_ms.max(b.remote_modified_ms);
        bm.cmp(&am).then(a.title.to_lowercase().cmp(&b.title.to_lowercase()))
    });
    Ok((entries, remote.take_trace()))
}

fn mint_copy_id(tag: &str) -> String {
    use std::sync::atomic::{AtomicUsize, Ordering};
    static SEQ: AtomicUsize = AtomicUsize::new(1);
    format!("copy-{}-{}-{tag}", now_ms(), SEQ.fetch_add(1, Ordering::Relaxed))
}

/// Snapshot the current remote primary copy of `book_id` into
/// `.books/<bookId>/copies/<copyId>/` before overwriting it.
fn archive_remote_primary(
    remote: &mut dyn RemoteStore,
    book_id: &str,
    existing: &BookManifest,
    tag: &str,
    label: &str,
) -> Result<(String, usize), String> {
    if existing.files.len() > MAX_PULL_FILES {
        return Err(format!("Remote manifest exceeds file limit ({MAX_PULL_FILES})"));
    }
    let copy_id = mint_copy_id(tag);
    let src_dir = remote_book_dir(book_id);
    let dst_dir = remote_copy_dir(book_id, &copy_id);
    let mut transferred = 0usize;
    let mut total_bytes = 0u64;
    for f in &existing.files {
        let src_path = format!("{src_dir}/{}", f.path);
        let Some(bytes) = remote.read(&src_path) else {
            return Err(format!("Failed to read remote file for backup: {src_path}"));
        };
        if bytes.len() as u64 > MAX_PULL_FILE_BYTES {
            return Err(format!("Remote backup file exceeds size limit: {src_path}"));
        }
        total_bytes = total_bytes.saturating_add(bytes.len() as u64);
        if total_bytes > MAX_PULL_TOTAL_BYTES {
            return Err("Remote backup exceeds cumulative transfer budget".into());
        }
        let dst_path = format!("{dst_dir}/{}", f.path);
        remote.write(&dst_path, &bytes)?;
        transferred += 1;
    }
    let mut copy_manifest = existing.clone();
    copy_manifest.copy_id = Some(copy_id.clone());
    copy_manifest.copy_label = Some(label.to_string());
    let manifest_bytes =
        serde_json::to_vec_pretty(&copy_manifest).map_err(|e| e.to_string())?;
    remote.write(&format!("{dst_dir}/manifest.json"), &manifest_bytes)?;
    transferred += 1;
    Ok((copy_id, transferred))
}

/// Snapshot the current LOCAL book into `.books/<bookId>/copies/<copyId>/` on
/// the remote sync host before overwriting local during a force pull.
fn archive_local_to_remote(
    local: &dyn PageStore,
    remote: &mut dyn RemoteStore,
    local_manifest: &BookManifest,
    tag: &str,
    label: &str,
) -> Result<(String, usize), String> {
    let copy_id = mint_copy_id(tag);
    let dst_dir = remote_copy_dir(&local_manifest.book_id, &copy_id);
    let mut transferred = 0usize;
    for f in &local_manifest.files {
        let Some(local_path) = bundle_to_local_path(&local_manifest.book_id, &f.path) else {
            continue;
        };
        let Some(bytes) = local.read(&local_path) else {
            return Err(format!("Failed to read local file for backup: {local_path}"));
        };
        remote.write(&format!("{dst_dir}/{}", f.path), &bytes)?;
        transferred += 1;
    }
    let mut copy_manifest = local_manifest.clone();
    copy_manifest.copy_id = Some(copy_id.clone());
    copy_manifest.copy_label = Some(label.to_string());
    let manifest_bytes =
        serde_json::to_vec_pretty(&copy_manifest).map_err(|e| e.to_string())?;
    remote.write(&format!("{dst_dir}/manifest.json"), &manifest_bytes)?;
    transferred += 1;
    Ok((copy_id, transferred))
}

/// Push a local book to `.books/<bookId>/` on the designated sync host.
/// If the remote already has a copy with a different SHA-256 and either
/// `force == true` or the remote diverged from our last-synced baseline, an
/// additional backup copy of the existing remote state is saved under
/// `.books/<bookId>/copies/<copyId>/` before overwriting.
pub fn push_book(
    local: &mut dyn PageStore,
    remote: &mut dyn RemoteStore,
    book_id: &str,
    force: bool,
) -> BookSyncActionReport {
    let mut rep = BookSyncActionReport {
        ok: false,
        book_id: book_id.to_string(),
        created_book_id: None,
        saved_remote_copy_id: None,
        files_transferred: 0,
        message: String::new(),
        errors: Vec::new(),
        trace: Vec::new(),
    };
    if !valid_id(book_id) {
        rep.errors.push("Invalid book id".into());
        return rep;
    }
    if !remote.available() {
        rep.errors
            .push(format!("{} provider unavailable", remote.kind().label()));
        return rep;
    }
    let Some(local_manifest) = build_local_manifest(local, book_id) else {
        rep.errors.push(format!("Book '{book_id}' not found locally"));
        return rep;
    };
    if let Err(e) = remote.test_connection() {
        rep.errors.push(e);
        rep.trace = remote.take_trace();
        return rep;
    }
    if let Err(e) = remote.ensure_dir(BOOKS_REMOTE_ROOT) {
        rep.errors.push(e);
        rep.trace = remote.take_trace();
        return rep;
    }

    let remote_dir = remote_book_dir(book_id);
    let existing_remote = read_remote_manifest(remote, &remote_dir);
    let baseline = read_baseline(local, book_id);

    if let Some(rem) = &existing_remote {
        if rem.book_sha256 == local_manifest.book_sha256 {
            write_baseline(local, book_id, &local_manifest.book_sha256);
            rep.ok = true;
            rep.message = format!("'{}' is already up to date on remote", local_manifest.title);
            rep.trace = remote.take_trace();
            return rep;
        }
        // Save an additional copy on remote whenever remote differs from our
        // baseline OR whenever a force push overwrites a differing remote copy.
        let remote_matches_baseline = baseline
            .as_ref()
            .map(|b| b.synced_sha256 == rem.book_sha256)
            .unwrap_or(false);
        if force || !remote_matches_baseline {
            match archive_remote_primary(
                remote,
                book_id,
                rem,
                "push-backup",
                "Remote snapshot before push",
            ) {
                Ok((cid, n)) => {
                    rep.saved_remote_copy_id = Some(cid);
                    rep.files_transferred += n;
                }
                Err(e) => {
                    rep.errors.push(e);
                    rep.trace = remote.take_trace();
                    return rep;
                }
            }
        }
    }

    let old_map: HashMap<&str, &str> = existing_remote
        .as_ref()
        .map(|m| {
            m.files
                .iter()
                .map(|f| (f.path.as_str(), f.sha256.as_str()))
                .collect()
        })
        .unwrap_or_default();

    for f in &local_manifest.files {
        if old_map.get(f.path.as_str()).copied() == Some(f.sha256.as_str()) {
            continue;
        }
        let Some(local_path) = bundle_to_local_path(book_id, &f.path) else {
            continue;
        };
        let Some(bytes) = local.read(&local_path) else {
            rep.errors.push(format!("Missing local file: {local_path}"));
            rep.trace = remote.take_trace();
            return rep;
        };
        if let Err(e) = remote.write(&format!("{remote_dir}/{}", f.path), &bytes) {
            rep.errors.push(e);
            rep.trace = remote.take_trace();
            return rep;
        }
        rep.files_transferred += 1;
    }

    // Remove obsolete files from the remote primary directory.
    if let Some(rem) = &existing_remote {
        let local_paths: BTreeSet<&str> =
            local_manifest.files.iter().map(|f| f.path.as_str()).collect();
        for old_f in &rem.files {
            if !local_paths.contains(old_f.path.as_str()) {
                remote.remove(&format!("{remote_dir}/{}", old_f.path));
            }
        }
    }

    // Commit by writing manifest.json last.
    let manifest_bytes = match serde_json::to_vec_pretty(&local_manifest) {
        Ok(b) => b,
        Err(e) => {
            rep.errors.push(e.to_string());
            rep.trace = remote.take_trace();
            return rep;
        }
    };
    if let Err(e) = remote.write(&format!("{remote_dir}/manifest.json"), &manifest_bytes) {
        rep.errors.push(e);
        rep.trace = remote.take_trace();
        return rep;
    }
    rep.files_transferred += 1;
    write_baseline(local, book_id, &local_manifest.book_sha256);
    rep.ok = true;
    rep.message = match &rep.saved_remote_copy_id {
        Some(cid) => format!(
            "Pushed '{}' (previous remote saved as {cid})",
            local_manifest.title
        ),
        None => format!("Pushed '{}'", local_manifest.title),
    };
    rep.trace = remote.take_trace();
    rep
}

/// Pull a book (or a specific remote copy) from `.books/<bookId>/` to local.
///
/// - When `pull_as_title` is `Some(title)`: creates a brand-new local book copy
///   with a fresh book ID and remapped doc paths so the user can keep multiple
///   local copies side by side.
/// - Otherwise replaces the local book `book_id`. If local exists with a
///   different SHA-256 and either local diverged from baseline, `force == true`,
///   or a non-primary `copy_id` is pulled, an additional copy of the local book
///   is saved to `.books/<bookId>/copies/<copyId>/` on the remote first so no
///   local work is lost.
pub fn pull_book(
    local: &mut dyn PageStore,
    remote: &mut dyn RemoteStore,
    book_id: &str,
    copy_id: Option<&str>,
    pull_as_title: Option<&str>,
    force: bool,
) -> BookSyncActionReport {
    let mut rep = BookSyncActionReport {
        ok: false,
        book_id: book_id.to_string(),
        created_book_id: None,
        saved_remote_copy_id: None,
        files_transferred: 0,
        message: String::new(),
        errors: Vec::new(),
        trace: Vec::new(),
    };
    if !valid_id(book_id) {
        rep.errors.push("Invalid book id".into());
        return rep;
    }
    let cid = copy_id.unwrap_or("").trim();
    if !cid.is_empty() && cid != "primary" && !valid_id(cid) {
        rep.errors.push("Invalid remote copy id".into());
        return rep;
    }
    if !remote.available() {
        rep.errors
            .push(format!("{} provider unavailable", remote.kind().label()));
        return rep;
    }
    if let Err(e) = remote.test_connection() {
        rep.errors.push(e);
        rep.trace = remote.take_trace();
        return rep;
    }

    let src_dir = remote_copy_dir(book_id, cid);
    let Some(remote_manifest) = read_remote_manifest(remote, &src_dir) else {
        rep.errors.push(format!("Remote manifest not found at {src_dir}"));
        rep.trace = remote.take_trace();
        return rep;
    };

    // Mode 1: "Pull as..." — create a brand-new independent local book.
    if let Some(raw_title) = pull_as_title {
        let new_title = raw_title.trim();
        if new_title.is_empty() {
            rep.errors.push("New book title cannot be empty".into());
            rep.trace = remote.take_trace();
            return rep;
        }
        // Stage downloads on disk so a network error cannot leave a partial
        // book and the whole book is never retained in memory.
        if remote_manifest.files.len() > MAX_PULL_FILES {
            rep.errors.push(format!(
                "Remote manifest lists too many files ({} > {MAX_PULL_FILES})",
                remote_manifest.files.len()
            ));
            rep.trace = remote.take_trace();
            return rep;
        }
        let mut stage = PullStage::new(book_id);
        for f in &remote_manifest.files {
            if let Err(error) = stage.download(local, remote, &src_dir, f, &f.path) {
                rep.errors.push(error);
                rep.trace = remote.take_trace();
                return rep;
            }
            rep.files_transferred += 1;
        }

        let created = match LibraryStore::new(local).create_book(new_title) {
            Ok(b) => b,
            Err(e) => {
                stage.cleanup(local);
                rep.errors.push(e);
                rep.trace = remote.take_trace();
                return rep;
            }
        };
        let new_id = created.meta.id.clone();

        let old_doc_prefix = format!("docs/{book_id}--");
        let new_doc_prefix = format!("docs/{new_id}--");
        let mut book_file: Option<BookFile> = None;

        for (rel, staged_path) in &stage.files {
            let Some(bytes) = local.read(staged_path) else {
                stage.cleanup(local);
                rep.errors.push(format!("Failed to read staged file: {rel}"));
                rep.trace = remote.take_trace();
                return rep;
            };
            if rel == "book.json" {
                match serde_json::from_slice::<BookFile>(&bytes) {
                    Ok(mut bf) => {
                        bf.meta.id = new_id.clone();
                        bf.meta.title = new_title.to_string();
                        book_file = Some(bf);
                    }
                    Err(e) => {
                        stage.cleanup(local);
                        rep.errors.push(format!("Corrupt remote book.json: {e}"));
                        LibraryStore::new(local).delete_book(&new_id);
                        rep.trace = remote.take_trace();
                        return rep;
                    }
                }
            } else if let Some(rest) = rel.strip_prefix(&old_doc_prefix) {
                let dst = format!("{new_doc_prefix}{rest}");
                if let Err(e) = local.write(&dst, &bytes) {
                    stage.cleanup(local);
                    rep.errors.push(e);
                    LibraryStore::new(local).delete_book(&new_id);
                    rep.trace = remote.take_trace();
                    return rep;
                }
            }
        }

        if let Some(mut bf) = book_file {
            if let Err(e) = LibraryStore::new(local).save_book(&mut bf) {
                stage.cleanup(local);
                rep.errors.push(e);
                LibraryStore::new(local).delete_book(&new_id);
                rep.trace = remote.take_trace();
                return rep;
            }
        }
        stage.cleanup(local);
        rep.ok = true;
        rep.created_book_id = Some(new_id);
        rep.message = format!("Pulled copy as '{new_title}'");
        rep.trace = remote.take_trace();
        return rep;
    }

    // Mode 2: Regular pull into `book_id`.
    let local_manifest = build_local_manifest(local, book_id);
    let baseline = read_baseline(local, book_id);
    let pulling_primary = cid.is_empty() || cid == "primary";

    if let Some(loc) = &local_manifest {
        if loc.book_sha256 == remote_manifest.book_sha256 {
            if pulling_primary {
                write_baseline(local, book_id, &remote_manifest.book_sha256);
            }
            rep.ok = true;
            rep.message = format!("'{}' is already up to date locally", loc.title);
            rep.trace = remote.take_trace();
            return rep;
        }
        // Save an additional copy of the LOCAL book on the remote whenever
        // local has unsynced edits, we're pulling an alternate copy, or force pull.
        let local_matches_baseline = baseline
            .as_ref()
            .map(|b| b.synced_sha256 == loc.book_sha256)
            .unwrap_or(false);
        if force || !local_matches_baseline || !pulling_primary {
            match archive_local_to_remote(
                local,
                remote,
                loc,
                "pull-backup",
                "Local snapshot before pull",
            ) {
                Ok((saved_id, n)) => {
                    rep.saved_remote_copy_id = Some(saved_id);
                    rep.files_transferred += n;
                }
                Err(e) => {
                    rep.errors.push(e);
                    rep.trace = remote.take_trace();
                    return rep;
                }
            }
        }
    }

    let local_map: HashMap<String, String> = local_manifest
        .as_ref()
        .map(|m| {
            m.files
                .iter()
                .map(|f| (f.path.clone(), f.sha256.clone()))
                .collect()
        })
        .unwrap_or_default();

    // Download every changed/missing file first, verifying SHA-256 before writing.
    if remote_manifest.files.len() > MAX_PULL_FILES {
        rep.errors.push(format!(
            "Remote manifest lists too many files ({} > {MAX_PULL_FILES})",
            remote_manifest.files.len()
        ));
        rep.trace = remote.take_trace();
        return rep;
    }
    let mut stage = PullStage::new(book_id);
    let mut pulled_meta: Option<crate::BookMeta> = None;
    for f in &remote_manifest.files {
        let Some(local_path) = bundle_to_local_path(book_id, &f.path) else {
            continue;
        };
        if local_map.get(&f.path).map(String::as_str) == Some(f.sha256.as_str()) {
            if f.path == "book.json" {
                if let Some(raw) = local.read(&local_path) {
                    if let Ok(bf) = serde_json::from_slice::<BookFile>(&raw) {
                        pulled_meta = Some(bf.meta);
                    }
                }
            }
            continue;
        }
        let bytes = match stage.download(local, remote, &src_dir, f, &local_path) {
            Ok(bytes) => bytes,
            Err(error) => {
                rep.errors.push(error);
                rep.trace = remote.take_trace();
                return rep;
            }
        };
        if f.path == "book.json" {
            match serde_json::from_slice::<BookFile>(&bytes) {
                Ok(bf) if bf.meta.id == book_id => pulled_meta = Some(bf.meta),
                Ok(bf) => {
                    stage.cleanup(local);
                    rep.errors.push(format!(
                        "Remote book.json id {:?} does not match expected {book_id:?}",
                        bf.meta.id
                    ));
                    rep.trace = remote.take_trace();
                    return rep;
                }
                Err(e) => {
                    stage.cleanup(local);
                    rep.errors.push(format!("Corrupt remote book.json: {e}"));
                    rep.trace = remote.take_trace();
                    return rep;
                }
            }
        }
        rep.files_transferred += 1;
    }

    for (dst, staged_path) in &stage.files {
        let Some(bytes) = local.read(staged_path) else {
            stage.cleanup(local);
            rep.errors.push(format!("Failed to read staged file: {dst}"));
            rep.trace = remote.take_trace();
            return rep;
        };
        if let Err(e) = local.write(dst, &bytes) {
            stage.cleanup(local);
            rep.errors.push(e);
            rep.trace = remote.take_trace();
            return rep;
        }
    }
    stage.cleanup(local);

    // Remove local doc files not present in the pulled manifest.
    let remote_paths: BTreeSet<&str> =
        remote_manifest.files.iter().map(|f| f.path.as_str()).collect();
    let doc_prefix = format!("docs/{book_id}--");
    for existing in local.list("docs") {
        if existing.starts_with(&doc_prefix) && !remote_paths.contains(existing.as_str()) {
            local.remove(&existing);
        }
    }

    if let Some(meta) = pulled_meta {
        if let Err(e) = LibraryStore::new(local).upsert_index(&meta) {
            rep.errors.push(e);
            rep.trace = remote.take_trace();
            return rep;
        }
    }
    if pulling_primary {
        write_baseline(local, book_id, &remote_manifest.book_sha256);
    }
    rep.ok = true;
    rep.message = match &rep.saved_remote_copy_id {
        Some(saved) => format!(
            "Pulled '{}' (previous local saved to remote as {saved})",
            remote_manifest.title
        ),
        None => format!("Pulled '{}'", remote_manifest.title),
    };
    rep.trace = remote.take_trace();
    rep
}

/// Offload a local book: push it to the designated sync host (preserving any
/// differing remote copy as a backup copy), verify the remote manifest SHA
/// matches, and then remove the local copy.
pub fn offload_book(
    local: &mut dyn PageStore,
    remote: &mut dyn RemoteStore,
    book_id: &str,
) -> BookSyncActionReport {
    let Some(local_manifest) = build_local_manifest(local, book_id) else {
        return BookSyncActionReport {
            ok: false,
            book_id: book_id.to_string(),
            created_book_id: None,
            saved_remote_copy_id: None,
            files_transferred: 0,
            message: String::new(),
            errors: vec![format!("Book '{book_id}' not found locally")],
            trace: Vec::new(),
        };
    };
    let mut rep = push_book(local, remote, book_id, false);
    if !rep.ok || !rep.errors.is_empty() {
        return rep;
    }
    // Safety verification: confirm remote primary manifest matches local SHA
    // before removing the local copy.
    let verified = read_remote_manifest(remote, &remote_book_dir(book_id))
        .map(|m| m.book_sha256 == local_manifest.book_sha256)
        .unwrap_or(false);
    rep.trace.extend(remote.take_trace());
    if !verified {
        rep.ok = false;
        rep.errors.push(
            "Verification failed: remote manifest SHA-256 did not match local; local copy kept"
                .into(),
        );
        return rep;
    }
    LibraryStore::new(local).delete_book(book_id);
    remove_baseline(local, book_id);
    rep.message = match &rep.saved_remote_copy_id {
        Some(cid) => format!(
            "Offloaded '{}' to remote (previous remote saved as {cid})",
            local_manifest.title
        ),
        None => format!("Offloaded '{}' to remote and removed local copy", local_manifest.title),
    };
    rep
}

/// Delete zero or more selected remote copies of `book_id` from `.books/`.
/// Pass `""` or `"primary"` in `copy_ids` to delete the primary copy, and/or
/// specific `copy_id`s to delete additional backup copies.
pub fn delete_remote_copies(
    remote: &mut dyn RemoteStore,
    book_id: &str,
    copy_ids: &[String],
) -> BookSyncActionReport {
    let mut rep = BookSyncActionReport {
        ok: false,
        book_id: book_id.to_string(),
        created_book_id: None,
        saved_remote_copy_id: None,
        files_transferred: 0,
        message: String::new(),
        errors: Vec::new(),
        trace: Vec::new(),
    };
    if !valid_id(book_id) {
        rep.errors.push("Invalid book id".into());
        return rep;
    }
    if copy_ids.is_empty() {
        rep.ok = true;
        rep.message = "No remote copies selected".into();
        return rep;
    }
    if !remote.available() {
        rep.errors
            .push(format!("{} provider unavailable", remote.kind().label()));
        return rep;
    }
    if let Err(e) = remote.test_connection() {
        rep.errors.push(e);
        rep.trace = remote.take_trace();
        return rep;
    }

    let mut deleted = 0usize;
    for raw_cid in copy_ids {
        let cid = raw_cid.trim();
        let is_primary = cid.is_empty() || cid == "primary";
        if !is_primary && !valid_id(cid) {
            rep.errors.push(format!("Invalid copy id: {cid}"));
            continue;
        }
        let dir = remote_copy_dir(book_id, cid);
        if let Some(m) = read_remote_manifest(remote, &dir) {
            for f in &m.files {
                remote.remove(&format!("{dir}/{}", f.path));
                rep.files_transferred += 1;
            }
        }
        remote.remove(&format!("{dir}/manifest.json"));
        rep.files_transferred += 1;
        if !is_primary {
            remote.remove_dir(&dir);
        }
        deleted += 1;
    }

    // If neither primary nor any additional copies remain, clean up the book folder.
    let (_, remaining) = inspect_remote_copies(remote, book_id);
    if remaining.is_empty() {
        remote.remove_dir(&format!("{}/copies", remote_book_dir(book_id)));
        remote.remove_dir(&remote_book_dir(book_id));
    }

    rep.ok = rep.errors.is_empty();
    rep.message = format!("Deleted {deleted} remote cop{}", if deleted == 1 { "y" } else { "ies" });
    rep.trace = remote.take_trace();
    rep
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::providers::ProviderKind;
    use crate::{MemoryStore, PageBackground, PageSetup, PageVector};

    struct FakeRemote {
        files: BTreeMap<String, Vec<u8>>,
        dirs: BTreeSet<String>,
    }

    impl FakeRemote {
        fn new() -> Self {
            Self {
                files: BTreeMap::new(),
                dirs: BTreeSet::new(),
            }
        }
    }

    impl RemoteStore for FakeRemote {
        fn kind(&self) -> ProviderKind {
            ProviderKind::WebDav
        }
        fn available(&self) -> bool {
            true
        }
        fn read(&mut self, path: &str) -> Option<Vec<u8>> {
            self.files.get(path.trim_start_matches('/')).cloned()
        }
        fn write(&mut self, path: &str, bytes: &[u8]) -> Result<(), String> {
            let clean = path.trim_start_matches('/').to_string();
            // Record parent dirs too
            let mut cur = String::new();
            let parts: Vec<&str> = clean.split('/').collect();
            for p in &parts[..parts.len().saturating_sub(1)] {
                if !cur.is_empty() {
                    cur.push('/');
                }
                cur.push_str(p);
                self.dirs.insert(cur.clone());
            }
            self.files.insert(clean, bytes.to_vec());
            Ok(())
        }
        fn remove(&mut self, path: &str) {
            self.files.remove(path.trim_start_matches('/'));
        }
        fn list(&mut self, prefix: &str) -> Vec<String> {
            let pre = prefix.trim_matches('/');
            self.files
                .keys()
                .filter(|k| {
                    pre.is_empty()
                        || k.as_str() == pre
                        || k.starts_with(&format!("{pre}/"))
                })
                .cloned()
                .collect()
        }
        fn ensure_dir(&mut self, dir: &str) -> Result<(), String> {
            self.dirs.insert(dir.trim_matches('/').to_string());
            Ok(())
        }
        fn remove_dir(&mut self, dir: &str) {
            let clean = dir.trim_matches('/').to_string();
            self.dirs.remove(&clean);
        }
    }

    fn seed_book(store: &mut MemoryStore, title: &str, tile_bytes: &[u8]) -> String {
        let mut lib = LibraryStore::new(store);
        let mut book = lib.create_book(title).unwrap();
        let id = book.meta.id.clone();
        book.page_order.push("p1".into());
        book.pages.insert(
            "p1".into(),
            PageVector {
                id: "p1".into(),
                background: PageBackground::Blank,
                cells: Vec::new(),
                objects: Vec::new(),
                setup: PageSetup {
                    gutter: 20.0,
                    border_width: 2.0,
                    border_color: "#101014".into(),
                },
            },
        );
        lib.save_book(&mut book).unwrap();
        store
            .write(&format!("docs/{id}--p1/tiles/0,0.png"), tile_bytes)
            .unwrap();
        store
            .write(&format!("docs/{id}--p1/history.json"), b"{\"version\":1,\"tileSize\":256,\"undo\":[],\"redo\":[]}")
            .unwrap();
        id
    }

    #[test]
    fn sha256_matches_nist_vectors() {
        assert_eq!(
            sha256_hex(b""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        assert_eq!(
            sha256_hex(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
        assert_eq!(
            sha256_hex(b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        );
    }

    #[test]
    fn push_detects_sha_changes_offloads_pulls_and_preserves_conflict_copies() {
        let mut local = MemoryStore::new();
        let mut remote = FakeRemote::new();

        let id = seed_book(&mut local, "Episode 1", b"tile-v1");
        let (list, _) = list_book_sync_status(&mut local, &mut remote).unwrap();
        assert!(remote.dirs.contains(".books"));
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].status, BookSyncState::LocalOnly);

        // Push local -> remote (.books/<id>/...) including history.json
        let p1 = push_book(&mut local, &mut remote, &id, false);
        assert!(p1.ok, "{p1:?}");
        assert!(remote.read(&format!(".books/{id}/manifest.json")).is_some());
        assert!(remote.read(&format!(".books/{id}/docs/{id}--p1/history.json")).is_some());

        let (list, _) = list_book_sync_status(&mut local, &mut remote).unwrap();
        assert_eq!(list[0].status, BookSyncState::InSync);

        // Modify local tile -> SHA changes -> LocalNewer
        local
            .write(&format!("docs/{id}--p1/tiles/0,0.png"), b"tile-v2-local")
            .unwrap();
        let (list, _) = list_book_sync_status(&mut local, &mut remote).unwrap();
        assert_eq!(list[0].status, BookSyncState::LocalNewer);
        assert_eq!(list[0].changed_files, 1);

        // Force push when remote differs -> saves remote backup copy AND updates primary
        let p2 = push_book(&mut local, &mut remote, &id, true);
        assert!(p2.ok, "{p2:?}");
        let backup_copy_id = p2.saved_remote_copy_id.expect("backup copy saved");
        let (list, _) = list_book_sync_status(&mut local, &mut remote).unwrap();
        assert_eq!(list[0].status, BookSyncState::InSync);
        assert_eq!(list[0].remote_copies.len(), 2, "primary + 1 backup copy");

        // Local edits again, then pull the OLD backup copy -> saves local to remote as another copy!
        local
            .write(&format!("docs/{id}--p1/tiles/0,0.png"), b"tile-v3-local")
            .unwrap();
        let pull_old = pull_book(&mut local, &mut remote, &id, Some(&backup_copy_id), None, false);
        assert!(pull_old.ok, "{pull_old:?}");
        assert!(pull_old.saved_remote_copy_id.is_some(), "local saved to remote before overwrite");
        assert_eq!(
            local.read(&format!("docs/{id}--p1/tiles/0,0.png")).unwrap(),
            b"tile-v1"
        );

        // Pull as a separate local copy -> creates a new local book without overwriting original
        let pull_as = pull_book(&mut local, &mut remote, &id, None, Some("Episode 1 (Remote)"), false);
        assert!(pull_as.ok, "{pull_as:?}");
        let new_id = pull_as.created_book_id.expect("created new book id");
        assert_ne!(new_id, id);
        assert_eq!(
            local.read(&format!("docs/{new_id}--p1/tiles/0,0.png")).unwrap(),
            b"tile-v2-local"
        );
        assert!(local.list("sync-state/pull-staging").is_empty());

        // Offload original book -> synced to remote and removed locally
        let off = offload_book(&mut local, &mut remote, &id);
        assert!(off.ok, "{off:?}");
        assert!(LibraryStore::new(&mut local).load_book(&id).is_none());
        let (list, _) = list_book_sync_status(&mut local, &mut remote).unwrap();
        let off_entry = list.iter().find(|e| e.book_id == id).unwrap();
        assert_eq!(off_entry.status, BookSyncState::RemoteOnly);
        assert!(!off_entry.local_exists && off_entry.remote_exists);

        // Delete selective remote copies (keep one, delete the rest)
        let all_copy_ids: Vec<String> = off_entry
            .remote_copies
            .iter()
            .map(|c| c.copy_id.clone())
            .collect();
        assert!(all_copy_ids.len() >= 3);
        let del1 = delete_remote_copies(&mut remote, &id, &[all_copy_ids[1].clone()]);
        assert!(del1.ok);
        let (remaining, _) = list_remote_copies(&mut remote, &id).unwrap();
        assert_eq!(remaining.len(), all_copy_ids.len() - 1);

        // Delete all remaining remote copies -> cleans up completely
        let rest_ids: Vec<String> = remaining.iter().map(|c| c.copy_id.clone()).collect();
        let del_all = delete_remote_copies(&mut remote, &id, &rest_ids);
        assert!(del_all.ok);
        let (after_all, _) = list_remote_copies(&mut remote, &id).unwrap();
        assert!(after_all.is_empty());
    }

    #[test]
    fn failed_pull_cleans_staging_and_creates_no_book() {
        let mut local = MemoryStore::new();
        let mut remote = FakeRemote::new();
        let id = seed_book(&mut local, "Episode", b"tile");
        assert!(push_book(&mut local, &mut remote, &id, false).ok);
        let manifest_path = format!(".books/{id}/manifest.json");
        let mut manifest: BookManifest =
            serde_json::from_slice(&remote.read(&manifest_path).unwrap()).unwrap();
        manifest.files[0].sha256 = "0".repeat(64);
        remote
            .write(&manifest_path, &serde_json::to_vec(&manifest).unwrap())
            .unwrap();
        let before = LibraryStore::new(&mut local).list_books().len();
        let report = pull_book(
            &mut local,
            &mut remote,
            &id,
            None,
            Some("Should not be created"),
            false,
        );
        assert!(!report.ok);
        assert!(local.list("sync-state/pull-staging").is_empty());
        assert_eq!(LibraryStore::new(&mut local).list_books().len(), before);
    }

    #[test]
    fn hostile_manifest_paths_and_spoofed_sha_are_rejected() {
        let mut local = MemoryStore::new();
        let mut remote = FakeRemote::new();
        let id = seed_book(&mut local, "SafeBook", b"tile");
        assert!(push_book(&mut local, &mut remote, &id, false).ok);
        let dir = remote_book_dir(&id);
        let manifest_path = format!("{dir}/manifest.json");
        let orig: BookManifest =
            serde_json::from_slice(&remote.read(&manifest_path).unwrap()).unwrap();

        // 1. Spoofed book_sha256 rejected
        let mut spoofed = orig.clone();
        spoofed.book_sha256 = "f".repeat(64);
        remote
            .write(&manifest_path, &serde_json::to_vec(&spoofed).unwrap())
            .unwrap();
        assert!(read_remote_manifest(&mut remote, &dir).is_none());

        // 2. Path pointing into copies/ rejected even with matching book_sha256
        let mut hostile = orig.clone();
        hostile.files.push(ManifestFileEntry {
            path: "copies/backup1/manifest.json".into(),
            sha256: "a".repeat(64),
            size: 10,
            modified_ms: 0,
        });
        hostile.book_sha256 = BookManifest::compute_book_sha(&hostile.files);
        remote
            .write(&manifest_path, &serde_json::to_vec(&hostile).unwrap())
            .unwrap();
        assert!(read_remote_manifest(&mut remote, &dir).is_none());
    }
}
