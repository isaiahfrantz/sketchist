//! sketchist-storage — //! Library / book / page metadata persisted through any PageStore — port of
//! `library.ts` (M6). DOM-free + testable; raster lives in PagePersistence
//! tiles (M6b), scenes live here.
use std::collections::HashMap;

use serde::{Deserialize, Serialize};

pub mod book_sync;
pub mod providers;

/// Page background: blank or a stock/user template id.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum PageBackground {
    Blank,
    Template { template_id: String },
}

/// Vector scene per page (cells/objects stay opaque JSON at this layer; the
/// drawing code parses them with the sketchist-core domain types).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PageVector {
    pub id: String,
    pub background: PageBackground,
    pub cells: Vec<serde_json::Value>,
    pub objects: Vec<serde_json::Value>,
    /// Page-level layout settings (slice J): gutter between cells and cell
    /// border thickness; serde-defaulted so old books load unchanged.
    #[serde(default = "default_page_setup")]
    pub setup: PageSetup,
}

/// Gutter / border thickness / border color stored per page (slice J+).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PageSetup {
    pub gutter: f64,
    pub border_width: f64,
    /// Page-wide default border line color (hex `#RRGGBB`, default black `#101014`).
    #[serde(default = "default_border_color")]
    pub border_color: String,
}

pub fn default_border_color() -> String {
    "#101014".to_string()
}

fn default_page_setup() -> PageSetup {
    PageSetup {
        gutter: 20.0,
        border_width: 2.0,
        border_color: default_border_color(),
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BookMeta {
    pub id: String,
    pub title: String,
    pub rtl: bool,
    pub cover_page_id: Option<String>,
    pub updated_at: String,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BookFile {
    pub meta: BookMeta,
    pub page_order: Vec<String>,
    pub pages: HashMap<String, PageVector>,
}

/// Generic JSON file in a store (book scenes, settings, template packs...).
pub fn read_json<T: serde::de::DeserializeOwned>(store: &dyn PageStore, path: &str) -> Option<T> {
    let raw = store.read(path)?;
    serde_json::from_slice(&raw).ok()
}

/// Like `read_json`, but distinguishes a missing file (`Ok(None)`) from a
/// corrupt/unparseable JSON file (`Err(...)`) so callers never silently wipe
/// an existing index on parse failure.
pub fn read_json_checked<T: serde::de::DeserializeOwned>(
    store: &dyn PageStore,
    path: &str,
) -> Result<Option<T>, String> {
    let Some(raw) = store.read(path) else {
        return Ok(None);
    };
    serde_json::from_slice(&raw)
        .map(Some)
        .map_err(|e| format!("corrupt json at {path}: {e}"))
}

pub fn write_json(store: &mut dyn PageStore, path: &str, value: &(impl Serialize + ?Sized)) -> Result<(), String> {
    let bytes = serde_json::to_vec(value).map_err(|e| e.to_string())?;
    store.write(path, &bytes)?;
    Ok(())
}

/// Page persistence doc id inside the library namespace.
pub fn page_doc_id(book_id: &str, page_id: &str) -> String {
    format!("{book_id}--{page_id}")
}

/// Cell-canvas raster doc id (per cell, inside the same book namespace).
pub fn cell_doc_id(book_id: &str, page_id: &str, cell_id: &str) -> String {
    format!("{book_id}--{page_id}--{cell_id}")
}

/// Byte store abstraction (OPFS/IDB on web, files on desktop, remote sync
/// behind the same surface). Sync by design: callers batch on their side.
pub trait PageStore {
    fn read(&self, path: &str) -> Option<Vec<u8>>;
    fn write(&mut self, path: &str, bytes: &[u8]) -> Result<(), String>;
    fn remove(&mut self, path: &str);
    /// IMP-03 contract: empty prefix lists everything; a dir prefix lists its
    /// contents (trailing slash tolerated); siblings stay isolated.
    fn list(&self, prefix: &str) -> Vec<String>;
    /// Optional last-modified timestamp in Unix milliseconds (used by SHA-256
    /// manifest sync to record per-file modification times).
    fn modified_ms(&self, _path: &str) -> Option<u64> {
        None
    }
}

/// Filesystem store: atomic writes (sibling temp + rename) so a crash never
/// leaves a half-written file; recursive `list` with the IMP-03 prefix rules.
pub struct LocalFsStore {
    root: std::path::PathBuf,
}

impl LocalFsStore {
    pub fn new(root: impl Into<std::path::PathBuf>) -> Self {
        Self { root: root.into() }
    }

    pub fn root(&self) -> &std::path::Path {
        &self.root
    }

    /// SEC-NEW-01.2/3: never follow symlinks, never list temp files.
    fn walk(dir: &std::path::Path, root: &std::path::Path, out: &mut Vec<String>) {
        let Ok(entries) = std::fs::read_dir(dir) else { return };
        for e in entries.flatten() {
            let Ok(ft) = e.file_type() else { continue };
            if ft.is_symlink() {
                continue;
            }
            let name = e.file_name().to_string_lossy().to_string();
            if is_temp_name(&name) {
                continue;
            }
            let p = e.path();
            if ft.is_dir() {
                Self::walk(&p, root, out);
            } else if let Ok(rel) = p.strip_prefix(root) {
                out.push(rel.to_string_lossy().replace('\\', "/"));
            }
        }
    }
}

/// Temp-file marker used by atomic writes (SEC-NEW-01.3).
fn is_temp_name(name: &str) -> bool {
    name.contains(".gpen-tmp-") || name.ends_with(".tmp")
}

/// SEC-NEW-01.1: reject empty/NUL/absolute/traversal/temp names.
fn safe_rel(rel: &str) -> Option<&str> {
    if rel.is_empty() || rel.contains('\0') {
        return None;
    }
    if rel.starts_with('/') || rel.starts_with('\\') {
        return None;
    }
    let p = std::path::Path::new(rel);
    for c in p.components() {
        if !matches!(c, std::path::Component::Normal(_)) {
            return None;
        }
    }
    let name = p.file_name()?.to_str()?;
    if is_temp_name(name) {
        return None;
    }
    Some(rel)
}

/// Identifier guard for doc/book/template/stamp ids (SEC-NEW-01.1 belt).
pub fn valid_id(id: &str) -> bool {
    !id.is_empty()
        && id != "."
        && id != ".."
        && !id.contains("..")
        && id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '.' | ',' | '-'))
}

impl LocalFsStore {
    /// Reject any path whose existing ancestor or leaf inside `self.root` is a
    /// symlink, preventing symlink confinement bypasses on read/write/list/remove.
    fn reject_symlinks(&self, rel: &str) -> Result<(), String> {
        let mut cur = self.root.clone();
        for comp in std::path::Path::new(rel).components() {
            cur.push(comp.as_os_str());
            match std::fs::symlink_metadata(&cur) {
                Ok(meta) if meta.file_type().is_symlink() => {
                    return Err(format!("refusing symlink inside library root: {}", cur.display()));
                }
                Ok(_) => {}
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => break,
                Err(e) => return Err(e.to_string()),
            }
        }
        Ok(())
    }
}

impl PageStore for LocalFsStore {
    fn read(&self, path: &str) -> Option<Vec<u8>> {
        let rel = safe_rel(path)?;
        self.reject_symlinks(rel).ok()?;
        std::fs::read(self.root.join(rel)).ok()
    }

    fn write(&mut self, path: &str, bytes: &[u8]) -> Result<(), String> {
        let rel = safe_rel(path).ok_or_else(|| format!("unsafe path: {path:?}"))?;
        self.reject_symlinks(rel)?;
        let dest = self.root.join(rel);
        if let Some(parent) = dest.parent() {
            std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
        // atomic + race-free: unique sibling temp, flush+sync, then rename over dest
        static SEQ: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
        let tmp = {
            let mut name = dest.file_name().unwrap_or_default().to_os_string();
            name.push(format!(
                ".gpen-tmp-{}-{}",
                std::process::id(),
                SEQ.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
            ));
            dest.with_file_name(name)
        };
        {
            use std::io::Write;
            let write_res = std::fs::File::create(&tmp).and_then(|mut f| {
                f.write_all(bytes)?;
                f.sync_all()
            });
            if let Err(e) = write_res {
                let _ = std::fs::remove_file(&tmp);
                return Err(format!("temp write failed: {e}"));
            }
        }
        if let Err(e) = std::fs::rename(&tmp, &dest) {
            let _ = std::fs::remove_file(&tmp);
            return Err(e.to_string());
        }
        Ok(())
    }

    fn remove(&mut self, path: &str) {
        if let Some(rel) = safe_rel(path) {
            if self.reject_symlinks(rel).is_ok() {
                let _ = std::fs::remove_file(self.root.join(rel));
            }
        }
    }

    fn list(&self, prefix: &str) -> Vec<String> {
        let norm = prefix.trim_end_matches('/');
        if norm.is_empty() {
            let mut all = Vec::new();
            Self::walk(&self.root, &self.root, &mut all);
            return all;
        }
        // PERF-NEW-04.4: start the walk AT the prefix, not at the root
        let Some(rel) = safe_rel(norm) else { return Vec::new() };
        if self.reject_symlinks(rel).is_err() {
            return Vec::new();
        }
        let start = self.root.join(rel);
        let mut out = Vec::new();
        if let Ok(meta) = std::fs::symlink_metadata(&start) {
            if meta.is_dir() {
                Self::walk(&start, &self.root, &mut out);
            } else if meta.is_file() {
                out.push(norm.to_string());
            }
        }
        out
    }

    fn modified_ms(&self, path: &str) -> Option<u64> {
        let rel = safe_rel(path)?;
        self.reject_symlinks(rel).ok()?;
        let meta = std::fs::symlink_metadata(self.root.join(rel)).ok()?;
        let mtime = meta.modified().ok()?;
        let dur = mtime.duration_since(std::time::UNIX_EPOCH).ok()?;
        Some(dur.as_millis() as u64)
    }
}

/// In-memory store (tests + the web fallback path).
#[derive(Default)]
pub struct MemoryStore {
    files: HashMap<String, Vec<u8>>,
}

impl MemoryStore {
    pub fn new() -> Self {
        Self::default()
    }
}

impl PageStore for MemoryStore {
    fn read(&self, path: &str) -> Option<Vec<u8>> {
        self.files.get(path).cloned()
    }

    fn write(&mut self, path: &str, bytes: &[u8]) -> Result<(), String> {
        self.files.insert(path.to_string(), bytes.to_vec());
        Ok(())
    }

    fn remove(&mut self, path: &str) {
        self.files.remove(path);
    }

    fn list(&self, prefix: &str) -> Vec<String> {
        let norm = prefix.trim_end_matches('/');
        self.files
            .keys()
            .filter(|p| {
                if norm.is_empty() {
                    return true;
                }
                p.strip_prefix(norm)
                    .map(|rest| rest.starts_with('/') || rest.is_empty())
                    .unwrap_or(false)
            })
            .cloned()
            .collect()
    }
}

const LIBRARY_INDEX: &str = "library/index.json";

fn book_path(id: &str) -> String {
    format!("books/{id}/book.json")
}

fn now_ms() -> u128 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0)
}

/// Library/book shelf over any PageStore (port of `LibraryStore`).
pub struct LibraryStore<'a> {
    store: &'a mut dyn PageStore,
}

impl<'a> LibraryStore<'a> {
    pub fn new(store: &'a mut dyn PageStore) -> Self {
        Self { store }
    }

    /// Access the underlying store for document-level operations that must
    /// share the library lock (for example, cell deletion snapshots).
    pub fn store_mut(&mut self) -> &mut dyn PageStore {
        self.store
    }

    pub fn list_books(&mut self) -> Vec<BookMeta> {
        read_json::<Vec<BookMeta>>(self.store, LIBRARY_INDEX).unwrap_or_default()
    }

    fn write_index(&mut self, books: &[BookMeta]) -> Result<(), String> {
        write_json(self.store, LIBRARY_INDEX, books)
    }

    /// Collision-proof id: millis + counter (same-millisecond creates can't
    /// collide, IMP-02).
    pub fn create_book(&mut self, title: &str) -> Result<BookFile, String> {
        use std::sync::atomic::{AtomicUsize, Ordering};
        static SEQ: AtomicUsize = AtomicUsize::new(0);
        let id = format!("book-{}-{}", now_ms(), SEQ.fetch_add(1, Ordering::Relaxed));
        let meta = BookMeta {
            id,
            title: title.to_string(),
            rtl: false,
            cover_page_id: None,
            updated_at: now_ms().to_string(),
        };
        let mut file = BookFile {
            meta,
            page_order: Vec::new(),
            pages: HashMap::new(),
        };
        self.save_book(&mut file)?; // save_book maintains the index entry
        let last = self.list_books().first().map(|b| b.id.clone()).unwrap_or_default();
        Ok(self.load_book(&last).unwrap_or(file))
    }

    pub fn load_book(&mut self, id: &str) -> Option<BookFile> {
        read_json::<BookFile>(self.store, &book_path(id))
    }

    pub fn save_book(&mut self, file: &mut BookFile) -> Result<(), String> {
        file.meta.updated_at = now_ms().to_string();
        let bytes = serde_json::to_vec(file).map_err(|e| e.to_string())?;
        // BUG-STORAGE-01.4: a failed write must not touch the index
        self.store.write(&book_path(&file.meta.id), &bytes)?;
        let mut books = read_json_checked::<Vec<BookMeta>>(self.store, LIBRARY_INDEX)?
            .unwrap_or_default();
        match books.iter().position(|b| b.id == file.meta.id) {
            Some(i) => books[i] = file.meta.clone(),
            None => books.insert(0, file.meta.clone()),
        }
        self.write_index(&books)?;
        Ok(())
    }

    /// Update or insert `meta` in `library/index.json` without rewriting
    /// `books/{id}/book.json` (used by sync pull so the pulled `book.json`
    /// keeps its exact SHA-256 digest).
    pub fn upsert_index(&mut self, meta: &BookMeta) -> Result<(), String> {
        let mut books = read_json_checked::<Vec<BookMeta>>(self.store, LIBRARY_INDEX)?
            .unwrap_or_default();
        match books.iter().position(|b| b.id == meta.id) {
            Some(i) => books[i] = meta.clone(),
            None => books.insert(0, meta.clone()),
        }
        self.write_index(&books)
    }

    pub fn delete_book(&mut self, id: &str) {
        self.store.remove(&book_path(id));
        // BUG-13: purge the book's raster docs too, or their tiles leak in
        // OPFS/IDB and in every backup zip forever
        let prefix = format!("docs/{id}--");
        for p in self.store.list("docs") {
            if p.starts_with(&prefix) {
                self.store.remove(&p);
            }
        }
        let books: Vec<BookMeta> = self.list_books().into_iter().filter(|b| b.id != id).collect();
        let _ = self.write_index(&books);
    }
}

/// Library-level user templates: a saved page scene reusable across books.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UserTemplate {
    pub id: String,
    pub name: String,
    pub width: f64,
    pub height: f64,
    pub cells: Vec<serde_json::Value>,
    pub created_at: String,
}

const TEMPLATE_INDEX: &str = "templates/index.json";

pub struct TemplateStore<'a> {
    store: &'a mut dyn PageStore,
}

impl<'a> TemplateStore<'a> {
    pub fn new(store: &'a mut dyn PageStore) -> Self {
        Self { store }
    }

    pub fn list(&mut self) -> Vec<UserTemplate> {
        read_json::<Vec<UserTemplate>>(self.store, TEMPLATE_INDEX).unwrap_or_default()
    }

    pub fn save(&mut self, t: &UserTemplate) -> Result<(), String> {
        write_json(self.store, &format!("templates/{}.json", t.id), t)?;
        let mut all = self.list();
        match all.iter().position(|x| x.id == t.id) {
            Some(i) => all[i] = t.clone(),
            None => all.insert(0, t.clone()),
        }
        write_json(self.store, TEMPLATE_INDEX, &all)?;
        Ok(())
    }

    pub fn remove(&mut self, id: &str) {
        self.store.remove(&format!("templates/{id}.json"));
        let all: Vec<UserTemplate> = self.list().into_iter().filter(|x| x.id != id).collect();
        let _ = write_json(self.store, TEMPLATE_INDEX, &all);
    }
}

/// Custom repeat-cell templates (segment-stamp builder, DESIGN §3.1).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CellTemplate {
    pub id: String,
    pub name: String,
    pub spec: serde_json::Value,
    pub created_at: String,
}

const CELL_TEMPLATE_INDEX: &str = "cell-templates/index.json";

pub struct CellTemplateStore<'a> {
    store: &'a mut dyn PageStore,
}

impl<'a> CellTemplateStore<'a> {
    pub fn new(store: &'a mut dyn PageStore) -> Self {
        Self { store }
    }

    pub fn list(&mut self) -> Vec<CellTemplate> {
        read_json::<Vec<CellTemplate>>(self.store, CELL_TEMPLATE_INDEX).unwrap_or_default()
    }

    pub fn save(&mut self, t: &CellTemplate) -> Result<(), String> {
        write_json(self.store, &format!("cell-templates/{}.json", t.id), t)?;
        let mut all = self.list();
        match all.iter().position(|x| x.id == t.id) {
            Some(i) => all[i] = t.clone(),
            None => all.insert(0, t.clone()),
        }
        write_json(self.store, CELL_TEMPLATE_INDEX, &all)?;
        Ok(())
    }

    pub fn remove(&mut self, id: &str) {
        self.store.remove(&format!("cell-templates/{id}.json"));
        let all: Vec<CellTemplate> = self.list().into_iter().filter(|x| x.id != id).collect();
        let _ = write_json(self.store, CELL_TEMPLATE_INDEX, &all);
    }
}

/// User stamps/textures (DESIGN §4.3): PNG mask + metadata in the library.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StampMeta {
    pub id: String,
    pub name: String,
    pub width: u32,
    pub height: u32,
    /// tileable => usable as a repeating brush texture (v1: metadata only)
    pub tileable: bool,
    pub created_at: String,
}

const STAMP_INDEX: &str = "stamps/index.json";

fn stamp_png_path(id: &str) -> String {
    format!("stamps/{id}.png")
}

pub struct StampStore<'a> {
    store: &'a mut dyn PageStore,
}

impl<'a> StampStore<'a> {
    pub fn new(store: &'a mut dyn PageStore) -> Self {
        Self { store }
    }

    pub fn list(&mut self) -> Vec<StampMeta> {
        read_json::<Vec<StampMeta>>(self.store, STAMP_INDEX).unwrap_or_default()
    }

    pub fn save(&mut self, meta: &StampMeta, png: &[u8]) -> Result<(), String> {
        self.store.write(&stamp_png_path(&meta.id), png)?;
        write_json(self.store, &format!("stamps/{}.json", meta.id), meta)?;
        let mut all = self.list();
        match all.iter().position(|x| x.id == meta.id) {
            Some(i) => all[i] = meta.clone(),
            None => all.insert(0, meta.clone()),
        }
        write_json(self.store, STAMP_INDEX, &all)?;
        Ok(())
    }

    pub fn read_png(&mut self, id: &str) -> Option<Vec<u8>> {
        self.store.read(&stamp_png_path(id))
    }

    pub fn remove(&mut self, id: &str) {
        self.store.remove(&stamp_png_path(id));
        self.store.remove(&format!("stamps/{id}.json"));
        let all: Vec<StampMeta> = self.list().into_iter().filter(|x| x.id != id).collect();
        let _ = write_json(self.store, STAMP_INDEX, &all);
    }
}

/// Crash-safe tile persistence (port of `PagePersistence`): dirty tiles are
/// encoded to PNG and written under `docs/{doc}/tiles/`; failed writes stay
/// pending so the next saveNow retries them (BUG-06).
pub mod persistence {
    use sketchist_core::raster::TileGrid;
    use sketchist_format::{decode_tile_png, encode_tile_png};

    use crate::PageStore;

    /// Crash-safe tile persistence (port of `PagePersistence`): dirty tiles
    /// are snapshotted AT QUEUE TIME so debounced background saves stay
    /// race-free while the artist keeps drawing, encoded to PNG under
    /// `docs/{doc}/tiles/{key}.png`, and failed writes stay pending so the
    /// next saveNow retries them (BUG-06). `load` restores a doc from disk.
    pub struct PagePersistence {
        doc_id: String,
        /// (tile key, tile size, straight-alpha RGBA snapshot)
        pending: Vec<(String, u32, Vec<u8>)>,
    }

    impl PagePersistence {
        pub fn new(doc_id: &str) -> Self {
            Self { doc_id: doc_id.to_string(), pending: Vec::new() }
        }

        /// Queue tiles with their bytes AS THEY ARE NOW (queue-time snapshot).
        pub fn mark_dirty(&mut self, grid: &TileGrid, keys: &[String]) {
            for k in keys {
                let (tx, ty) = TileGrid::tile_index(k);
                if let Some(slot) =
                    self.pending.iter_mut().find(|(pk, _, _)| pk == k)
                {
                    // CORR-NEW-01: re-queuing a tile REFRESHES its snapshot
                    // (TS: `this.pending.set(k, snap)`); keeping the first-dab
                    // bytes would silently lose every later dab in the window.
                    slot.1 = grid.tile_size;
                    slot.2 = grid.tile_bytes(tx, ty);
                    continue;
                }
                self.pending
                    .push((k.clone(), grid.tile_size, grid.tile_bytes(tx, ty)));
            }
        }

        pub fn pending_keys(&self) -> Vec<String> {
            self.pending.iter().map(|(k, _, _)| k.clone()).collect()
        }

        /// Write every pending tile; returns true when everything landed.
        /// Failed writes stay pending for the next attempt (BUG-06).
        pub fn save_now(&mut self, store: &mut dyn PageStore) -> bool {
            let mut ok = true;
            let mut still: Vec<(String, u32, Vec<u8>)> = Vec::new();
            for (key, size, bytes) in std::mem::take(&mut self.pending) {
                let png = match encode_tile_png(&bytes, size) {
                    Ok(p) => p,
                    Err(_) => {
                        ok = false;
                        still.push((key, size, bytes));
                        continue;
                    }
                };
                let path = format!("docs/{}/tiles/{key}.png", self.doc_id);
                if store.write(&path, &png).is_err() {
                    ok = false;
                    still.push((key, size, bytes));
                }
            }
            self.pending = still;
            ok
        }

        /// Restore every stored tile of `doc_id` into `grid`; returns the
        /// tile count. Corrupt/oversized PNGs are skipped, never fatal.
        pub fn load(grid: &mut TileGrid, store: &dyn PageStore, doc_id: &str) -> usize {
            // SEC-NEW-03.2: never trust a foreign doc id; SEC-NEW-03.3: only
            // exact tile keys land, and only tile-sized PNGs are accepted
            if !crate::valid_id(doc_id) {
                return 0;
            }
            let prefix = format!("docs/{doc_id}/tiles/");
            let tile = grid.tile_size;
            let mut n = 0;
            for path in store.list(&prefix) {
                if !path.ends_with(".png") {
                    continue;
                }
                let Some(raw) = store.read(&path) else { continue };
                let (rgba, w, h) = match decode_tile_png(&raw, tile) {
                    Ok(v) => v,
                    Err(_) => continue,
                };
                if (w, h) != (tile, tile) {
                    continue;
                }
                let key = &path[prefix.len()..path.len() - 4];
                let Some((tx, ty)) = TileGrid::parse_tile_index(key) else {
                    continue;
                };
                grid.set_tile(tx, ty, &rgba);
                n += 1;
            }
            // set_tile marks tiles dirty; drop that bookkeeping so an
            // unmodified loaded page never triggers a redundant autosave.
            // BUG-R3-03: save_pending must be cleared too, otherwise every
            // save re-encodes the whole page from disk.
            grid.take_dirty();
            let _ = grid.take_save_pending();
            n
        }
    }
}

/// Persisted per-page undo/redo history stored alongside page tiles at
/// `docs/{doc_id}/history.json`. Each tile snapshot is PNG-encoded and
/// base64-wrapped (empty string = unallocated/transparent tile) so history
/// survives app restarts, syncs cleanly inside `.books/<bookId>/`, and copies
/// with pages when duplicating pages across books.
pub mod history {
    use sketchist_format::{decode_tile_png, encode_tile_png};
    use serde::{Deserialize, Serialize};

    use crate::PageStore;

    /// Bounded history depth per stack (undo / redo) to keep synced bundles lean.
    pub const MAX_HISTORY_STEPS: usize = 40;
    const MAX_HISTORY_FILE_BYTES: usize = 64 * 1024 * 1024;
    const MAX_HISTORY_TILES_PER_STEP: usize = 256;
    const MAX_HISTORY_DECODED_BYTES: usize = 512 * 1024 * 1024;

    /// One tile snapshot in a history step: `(tile_key "tx,ty", straight RGBA bytes or empty)`.
    pub type RawHistoryStep = (Vec<(String, Vec<u8>)>, Vec<(String, Vec<u8>)>);

    #[derive(Serialize, Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct StoredTile {
        key: String,
        /// Base64-encoded PNG of `tile_size x tile_size` RGBA, or empty for an
        /// unallocated transparent tile.
        png: String,
    }

    #[derive(Serialize, Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct StoredStep {
        before: Vec<StoredTile>,
        after: Vec<StoredTile>,
    }

    #[derive(Serialize, Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct StoredHistory {
        version: u32,
        tile_size: u32,
        undo: Vec<StoredStep>,
        redo: Vec<StoredStep>,
    }

    pub fn history_path(doc_id: &str) -> String {
        format!("docs/{doc_id}/history.json")
    }

    fn b64_encode(bytes: &[u8]) -> String {
        const T: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
        for chunk in bytes.chunks(3) {
            let b0 = chunk[0] as u32;
            let b1 = chunk.get(1).copied().unwrap_or(0) as u32;
            let b2 = chunk.get(2).copied().unwrap_or(0) as u32;
            let n = (b0 << 16) | (b1 << 8) | b2;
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

    fn b64_decode(s: &str) -> Option<Vec<u8>> {
        fn val(c: u8) -> Option<u8> {
            match c {
                b'A'..=b'Z' => Some(c - b'A'),
                b'a'..=b'z' => Some(c - b'a' + 26),
                b'0'..=b'9' => Some(c - b'0' + 52),
                b'+' => Some(62),
                b'/' => Some(63),
                _ => None,
            }
        }
        let clean: Vec<u8> = s.bytes().filter(|b| !b.is_ascii_whitespace()).collect();
        if clean.is_empty() {
            return Some(Vec::new());
        }
        if !clean.len().is_multiple_of(4) {
            return None;
        }
        let mut out = Vec::with_capacity((clean.len() / 4) * 3);
        for chunk in clean.chunks(4) {
            let a = val(chunk[0])? as u32;
            let b = val(chunk[1])? as u32;
            let c_pad = chunk[2] == b'=';
            let d_pad = chunk[3] == b'=';
            let c = if c_pad { 0 } else { val(chunk[2])? as u32 };
            let d = if d_pad { 0 } else { val(chunk[3])? as u32 };
            let n = (a << 18) | (b << 12) | (c << 6) | d;
            out.push(((n >> 16) & 0xFF) as u8);
            if !c_pad {
                out.push(((n >> 8) & 0xFF) as u8);
            }
            if !d_pad {
                out.push((n & 0xFF) as u8);
            }
        }
        Some(out)
    }

    fn encode_tiles(tiles: &[(String, Vec<u8>)], tile_size: u32) -> Vec<StoredTile> {
        let mut sorted: Vec<&(String, Vec<u8>)> = tiles.iter().collect();
        sorted.sort_by(|a, b| a.0.cmp(&b.0));
        let mut out = Vec::with_capacity(sorted.len());
        for (k, rgba) in sorted {
            let png = if rgba.is_empty() {
                String::new()
            } else {
                match encode_tile_png(rgba, tile_size) {
                    Ok(bytes) => b64_encode(&bytes),
                    Err(_) => continue,
                }
            };
            out.push(StoredTile {
                key: k.clone(),
                png,
            });
        }
        out
    }

    fn decode_tiles(tiles: &[StoredTile], tile_size: u32) -> Vec<(String, Vec<u8>)> {
        let mut out = Vec::with_capacity(tiles.len());
        for t in tiles {
            if t.png.is_empty() {
                out.push((t.key.clone(), Vec::new()));
                continue;
            }
            let Some(png) = b64_decode(&t.png) else {
                continue;
            };
            let Ok((rgba, w, h)) = decode_tile_png(&png, tile_size) else {
                continue;
            };
            if (w, h) == (tile_size, tile_size) {
                out.push((t.key.clone(), rgba));
            }
        }
        out
    }

    /// Persist a page's undo/redo history into `docs/{doc_id}/history.json`.
    /// Empty stacks remove any stale file so untouched pages stay minimal.
    pub fn save_history(
        store: &mut dyn PageStore,
        doc_id: &str,
        tile_size: u32,
        undo: &[RawHistoryStep],
        redo: &[RawHistoryStep],
    ) -> Result<(), String> {
        if !crate::valid_id(doc_id) {
            return Err("invalid doc id".into());
        }
        let path = history_path(doc_id);
        if undo.is_empty() && redo.is_empty() {
            store.remove(&path);
            return Ok(());
        }
        let undo_slice = if undo.len() > MAX_HISTORY_STEPS {
            &undo[undo.len() - MAX_HISTORY_STEPS..]
        } else {
            undo
        };
        let redo_slice = if redo.len() > MAX_HISTORY_STEPS {
            &redo[redo.len() - MAX_HISTORY_STEPS..]
        } else {
            redo
        };
        let doc = StoredHistory {
            version: 1,
            tile_size,
            undo: undo_slice
                .iter()
                .map(|(b, a)| StoredStep {
                    before: encode_tiles(b, tile_size),
                    after: encode_tiles(a, tile_size),
                })
                .collect(),
            redo: redo_slice
                .iter()
                .map(|(b, a)| StoredStep {
                    before: encode_tiles(b, tile_size),
                    after: encode_tiles(a, tile_size),
                })
                .collect(),
        };
        crate::write_json(store, &path, &doc)
    }

    /// Restore a page's persisted undo/redo stacks (empty when absent/corrupt).
    pub fn load_history(
        store: &dyn PageStore,
        doc_id: &str,
        expected_tile_size: u32,
    ) -> (Vec<RawHistoryStep>, Vec<RawHistoryStep>) {
        if !crate::valid_id(doc_id) {
            return (Vec::new(), Vec::new());
        }
        let Some(raw) = store.read(&history_path(doc_id)) else {
            return (Vec::new(), Vec::new());
        };
        if raw.len() > MAX_HISTORY_FILE_BYTES {
            return (Vec::new(), Vec::new());
        }
        let Ok(doc) = serde_json::from_slice::<StoredHistory>(&raw) else {
            return (Vec::new(), Vec::new());
        };
        if doc.version != 1
            || doc.tile_size != expected_tile_size
            || doc.undo.len() > MAX_HISTORY_STEPS
            || doc.redo.len() > MAX_HISTORY_STEPS
        {
            return (Vec::new(), Vec::new());
        }
        let Some(tile_bytes) = (expected_tile_size as usize)
            .checked_mul(expected_tile_size as usize)
            .and_then(|n| n.checked_mul(4))
            .filter(|n| *n > 0)
        else {
            return (Vec::new(), Vec::new());
        };
        let mut decoded_tiles = 0usize;
        for step in doc.undo.iter().chain(doc.redo.iter()) {
            if step.before.len() > MAX_HISTORY_TILES_PER_STEP
                || step.after.len() > MAX_HISTORY_TILES_PER_STEP
            {
                return (Vec::new(), Vec::new());
            }
            let non_empty = step.before.iter().filter(|t| !t.png.is_empty()).count()
                + step.after.iter().filter(|t| !t.png.is_empty()).count();
            let Some(next) = decoded_tiles.checked_add(non_empty) else {
                return (Vec::new(), Vec::new());
            };
            decoded_tiles = next;
        }
        if decoded_tiles
            .checked_mul(tile_bytes)
            .is_none_or(|bytes| bytes > MAX_HISTORY_DECODED_BYTES)
        {
            return (Vec::new(), Vec::new());
        }
        let undo = doc
            .undo
            .iter()
            .map(|s| {
                (
                    decode_tiles(&s.before, expected_tile_size),
                    decode_tiles(&s.after, expected_tile_size),
                )
            })
            .collect();
        let redo = doc
            .redo
            .iter()
            .map(|s| {
                (
                    decode_tiles(&s.before, expected_tile_size),
                    decode_tiles(&s.after, expected_tile_size),
                )
            })
            .collect();
        (undo, redo)
    }
}

#[cfg(test)]
mod persistence_tests {
    use super::persistence::PagePersistence;
    use super::{MemoryStore, PageStore};
    use sketchist_core::raster::{PageSize, TileGrid};

    /// Store that fails the first tile write, then works (BUG-06 shape).
    struct FlakyStore {
        inner: MemoryStore,
        fail: bool,
    }

    impl PageStore for FlakyStore {
        fn read(&self, path: &str) -> Option<Vec<u8>> {
            self.inner.read(path)
        }
        fn write(&mut self, path: &str, bytes: &[u8]) -> Result<(), String> {
            if self.fail && path.contains("tiles/") {
                self.fail = false;
                return Err("io down".to_string());
            }
            self.inner.write(path, bytes)
        }
        fn remove(&mut self, path: &str) {
            self.inner.remove(path)
        }
        fn list(&self, prefix: &str) -> Vec<String> {
            self.inner.list(prefix)
        }
    }

    #[test]
    fn bug06_failed_write_stays_pending_and_retries() {
        let mut grid = TileGrid::new(PageSize { width: 64, height: 64 }, 64);
        grid.set_pixel(3, 3, 10, 10, 10, 255);
        let mut store = FlakyStore { inner: MemoryStore::new(), fail: true };
        let mut persist = PagePersistence::new("d1");
        persist.mark_dirty(&grid, &[TileGrid::tile_key(0, 0)]);
        assert!(!persist.save_now(&mut store), "first pass fails on the tile");
        assert_eq!(persist.pending_keys(), vec!["0,0".to_string()]);
        assert!(persist.save_now(&mut store), "retry writes it");
        assert!(persist.pending_keys().is_empty());
        let tiles = store.list("docs/d1/tiles");
        assert_eq!(tiles.len(), 1);
        let png = store.read(&tiles[0]).unwrap();
        assert_eq!(&png[0..8], b"\x89PNG\r\n\x1a\n", "tiles land as PNG");
    }

    #[test]
    fn mark_dirty_snapshots_at_queue_time() {
        // BUG-STORAGE-01.2: bytes captured at mark_dirty, not at save time
        let mut grid = TileGrid::new(PageSize { width: 64, height: 64 }, 64);
        grid.set_pixel(3, 3, 10, 10, 10, 255);
        let mut persist = PagePersistence::new("d2");
        persist.mark_dirty(&grid, &[TileGrid::tile_key(0, 0)]);
        // artist keeps drawing on the same tile before the save runs
        grid.set_pixel(5, 5, 0, 255, 0, 255);
        let mut store = MemoryStore::new();
        assert!(persist.save_now(&mut store));
        let tiles = store.list("docs/d2/tiles");
        let png = store.read(&tiles[0]).unwrap();
        let (rgba, _, _) = sketchist_format::decode_tile_png(&png, 64).unwrap();
        let o = (3 * 64 + 3) * 4;
        assert_eq!(&rgba[o..o + 4], &[10, 10, 10, 255]);
        let o2 = (5 * 64 + 5) * 4;
        assert_eq!(&rgba[o2..o2 + 4], &[0, 0, 0, 0], "snapshot predates the later draw");
    }

    #[test]
    fn mark_dirty_refreshes_queued_snapshots() {
        // CORR-NEW-01: both dabs of one autosave window must land on disk
        let mut grid = TileGrid::new(PageSize { width: 64, height: 64 }, 64);
        grid.set_pixel(3, 3, 10, 10, 10, 255);
        let mut persist = PagePersistence::new("d4");
        persist.mark_dirty(&grid, &[TileGrid::tile_key(0, 0)]);
        grid.set_pixel(5, 5, 0, 255, 0, 255);
        persist.mark_dirty(&grid, &[TileGrid::tile_key(0, 0)]);
        let mut store = MemoryStore::new();
        assert!(persist.save_now(&mut store));
        let tiles = store.list("docs/d4/tiles");
        let png = store.read(&tiles[0]).unwrap();
        let (rgba, _, _) = sketchist_format::decode_tile_png(&png, 64).unwrap();
        let o1 = (3 * 64 + 3) * 4;
        assert_eq!(&rgba[o1..o1 + 4], &[10, 10, 10, 255]);
        let o2 = (5 * 64 + 5) * 4;
        assert_eq!(&rgba[o2..o2 + 4], &[0, 255, 0, 255]);
    }

    #[test]
    fn history_loader_rejects_excess_steps_before_decoding() {
        use super::history::{load_history, history_path};

        let mut store = MemoryStore::new();
        let steps = vec![serde_json::json!({"before": [], "after": []}); 41];
        let raw = serde_json::to_vec(&serde_json::json!({
            "version": 1,
            "tileSize": 256,
            "undo": steps,
            "redo": []
        }))
        .unwrap();
        store.write(&history_path("history-cap"), &raw).unwrap();
        let (undo, redo) = load_history(&store, "history-cap", 256);
        assert!(undo.is_empty());
        assert!(redo.is_empty());
    }

    #[test]
    fn load_leaves_the_grid_clean() {
        // CORR-NEW-01: loaded tiles must not re-dirty autosave
        let grid = TileGrid::new(PageSize { width: 256, height: 256 }, 256);
        let mut store = MemoryStore::new();
        let mut persist = PagePersistence::new("d5");
        persist.mark_dirty(&grid, &[TileGrid::tile_key(0, 0)]);
        assert!(persist.save_now(&mut store));
        let mut restored = TileGrid::new(PageSize { width: 256, height: 256 }, 256);
        assert_eq!(PagePersistence::load(&mut restored, &store, "d5"), 1);
        assert!(!restored.has_dirty());
    }

    #[test]
    fn load_restores_tiles_into_a_fresh_grid() {
        let mut grid = TileGrid::new(PageSize { width: 512, height: 512 }, 256);
        grid.set_pixel(300, 300, 1, 2, 3, 255);
        let mut store = MemoryStore::new();
        let mut persist = PagePersistence::new("d3");
        persist.mark_dirty(&grid, &[TileGrid::tile_key(1, 1)]);
        assert!(persist.save_now(&mut store));
        let mut restored = TileGrid::new(PageSize { width: 512, height: 512 }, 256);
        assert_eq!(PagePersistence::load(&mut restored, &store, "d3"), 1);
        assert_eq!(restored.get_pixel(300, 300), Some([1, 2, 3, 255]));
        // unknown doc loads nothing
        assert_eq!(PagePersistence::load(&mut restored, &store, "nope"), 0);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn page_vector(id: &str) -> PageVector {
        PageVector {
            id: id.to_string(),
            background: PageBackground::Template { template_id: "grid-2".to_string() },
            cells: Vec::new(),
            objects: Vec::new(),
            setup: super::default_page_setup(),
        }
    }

    #[test]
    fn library_create_save_load_delete_maintains_the_index() {
        let mut store = MemoryStore::new();
        let mut lib = LibraryStore::new(&mut store);
        assert!(lib.list_books().is_empty());
        let book = lib.create_book("Test Comics").unwrap();
        let titles: Vec<String> = lib.list_books().iter().map(|b| b.title.clone()).collect();
        assert_eq!(titles, vec!["Test Comics"]);
        let id = book.meta.id.clone();
        let mut file = lib.load_book(&id).unwrap();
        file.page_order = vec!["p1".to_string()];
        file.pages.insert("p1".to_string(), page_vector("p1"));
        file.meta.cover_page_id = Some("p1".to_string());
        lib.save_book(&mut file).unwrap();
        let loaded = lib.load_book(&id).unwrap();
        assert_eq!(
            loaded.pages["p1"].background,
            PageBackground::Template { template_id: "grid-2".to_string() }
        );
        assert_eq!(loaded.meta.cover_page_id.as_deref(), Some("p1"));
        lib.delete_book(&id);
        assert!(lib.list_books().is_empty());
        assert!(lib.load_book(&id).is_none());
    }

    #[test]
    fn delete_book_purges_raster_docs_bug13() {
        let mut store = MemoryStore::new();
        let _ = store.write("docs/bk--p1/tiles/0-0.png", &[1]);
        let _ = store.write("docs/bk--p1/tiles/0-1.png", &[2]);
        let _ = store.write("docs/other--p1/tiles/0-0.png", &[3]);
        let book_id;
        {
            let mut lib = LibraryStore::new(&mut store);
            let book = lib.create_book("x").unwrap();
            book_id = book.meta.id.clone();
        }
        // give the created book its own docs so delete purges exactly those
        let _ = store.write(&format!("docs/{book_id}--p1/t.png"), &[9]);
        {
            let mut lib = LibraryStore::new(&mut store);
            lib.delete_book(&book_id);
        }
        assert!(store.read(&format!("docs/{book_id}--p1/t.png")).is_none());
        assert!(store.read("docs/bk--p1/tiles/0-0.png").is_some(), "unrelated docs stay");
        assert!(store.read("docs/other--p1/tiles/0-0.png").is_some());
    }

    #[test]
    fn doc_ids_namespace_pages_and_cell_canvases() {
        assert_eq!(page_doc_id("b1", "p2"), "b1--p2");
        assert_eq!(cell_doc_id("b", "p", "c"), "b--p--c");
        assert_ne!(cell_doc_id("b", "p", "c"), page_doc_id("b", "p"));
    }

    #[test]
    fn read_write_json_round_trip_and_missing_is_null() {
        let mut store = MemoryStore::new();
        assert!(read_json::<serde_json::Value>(&store, "a/b.json").is_none());
        write_json(&mut store, "a/b.json", &serde_json::json!({ "hi": 1 })).unwrap();
        let back = read_json::<serde_json::Value>(&store, "a/b.json").unwrap();
        assert_eq!(back, serde_json::json!({ "hi": 1 }));
    }

    #[test]
    fn template_store_save_list_remove_maintains_its_index() {
        let mut store = MemoryStore::new();
        let mut t = TemplateStore::new(&mut store);
        assert!(t.list().is_empty());
        let tpl = UserTemplate {
            id: "t1".to_string(),
            name: "My layout".to_string(),
            width: 100.0,
            height: 200.0,
            cells: Vec::new(),
            created_at: "now".to_string(),
        };
        t.save(&tpl).unwrap();
        let names: Vec<String> = t.list().iter().map(|x| x.name.clone()).collect();
        assert_eq!(names, vec!["My layout"]);
        let renamed = UserTemplate { name: "Renamed".to_string(), ..tpl.clone() };
        t.save(&renamed).unwrap();
        let all = t.list();
        assert_eq!(all.len(), 1);
        assert_eq!(all[0].name, "Renamed");
        t.remove("t1");
        assert!(t.list().is_empty());
    }

    #[test]
    fn stamp_store_round_trips_png_bytes() {
        let mut store = MemoryStore::new();
        let mut s = StampStore::new(&mut store);
        let meta = StampMeta {
            id: "s1".to_string(),
            name: "grain".to_string(),
            width: 8,
            height: 8,
            tileable: true,
            created_at: "now".to_string(),
        };
        s.save(&meta, &[0x89, b'P', b'N', b'G']).unwrap();
        assert_eq!(s.read_png("s1"), Some(vec![0x89, b'P', b'N', b'G']));
        assert_eq!(s.list().len(), 1);
        s.remove("s1");
        assert!(s.read_png("s1").is_none());
        assert!(s.list().is_empty());
    }

    #[test]
    fn imp03_list_contract() {
        let mut s = MemoryStore::new();
        let _ = s.write("docs/a.png", &[1]);
        let _ = s.write("docs/b.png", &[1]);
        let _ = s.write("docs2/c.png", &[1]);
        let _ = s.write("docs-other/d.png", &[1]);
        let _ = s.write("top.json", &[1]);
        let mut all = s.list("");
        all.sort();
        assert_eq!(
            all,
            vec![
                "docs-other/d.png",
                "docs/a.png",
                "docs/b.png",
                "docs2/c.png",
                "top.json",
            ]
        );
        let mut docs = s.list("docs");
        docs.sort();
        assert_eq!(docs, vec!["docs/a.png", "docs/b.png"]);
        let mut docs_slash = s.list("docs/");
        docs_slash.sort();
        assert_eq!(docs_slash, vec!["docs/a.png", "docs/b.png"]);
        assert_eq!(s.list("docs2"), vec!["docs2/c.png"]);
        assert!(s.list("nonexistent").is_empty());
    }

    #[test]
    fn local_fs_store_rejects_traversal_and_symlinks() {
        // SEC-NEW-01.1/01.2: absolute, traversal and temp names are refused;
        // symlinked directories are neither followed nor listed
        let root = std::env::temp_dir().join(format!("gpen-sec-{}", now_ms()));
        std::fs::create_dir_all(&root).unwrap();
        let mut store = LocalFsStore::new(&root);
        assert!(store.write("/etc/passwd", b"x").is_err());
        assert!(store.write("../escape", b"x").is_err());
        assert!(store.write("a/../../escape", b"x").is_err());
        assert!(store.write("a.gpen-tmp-1", b"x").is_err());
        assert_eq!(store.read("../../etc/passwd"), None);
        store.write("docs/a.png", b"ok").unwrap();
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(
                std::path::Path::new("/etc"),
                root.join("docs/links"),
            )
            .unwrap();
        }
        let listed = store.list("docs");
        assert!(listed.iter().all(|p| !p.contains("links")), "{listed:?}");
        std::fs::remove_dir_all(&root).ok();
    }

    #[test]
    fn list_walks_only_the_prefix_subtree() {
        // PERF-NEW-04.4: prefix lists start at the prefix
        let root = std::env::temp_dir().join(format!("gpen-lst-{}", now_ms()));
        std::fs::create_dir_all(&root).unwrap();
        let mut store = LocalFsStore::new(&root);
        store.write("books/a.json", b"1").unwrap();
        store.write("books/b/c.json", b"2").unwrap();
        store.write("stamps/x.png", b"3").unwrap();
        let mut books = store.list("books");
        books.sort();
        assert_eq!(books, vec!["books/a.json", "books/b/c.json"]);
        assert_eq!(store.list("books/a.json"), vec!["books/a.json"]);
        std::fs::remove_dir_all(&root).ok();
    }

    #[test]
    fn load_skips_bad_keys_and_wrong_tile_sizes() {
        // SEC-NEW-03.2/03.3: only tile-sized PNGs under exact tile keys load
        use super::persistence::PagePersistence;
        use sketchist_core::raster::{PageSize, TileGrid};
        let mut store = MemoryStore::new();
        let good = sketchist_format::encode_tile_png(&vec![7u8; 64 * 64 * 4], 64).unwrap();
        let bad = sketchist_format::encode_tile_png(&vec![9u8; 64 * 64 * 4], 64).unwrap();
        store.write("docs/d/tiles/0,0.png", &good).unwrap();
        store.write("docs/d/tiles/zzz.png", &bad).unwrap();
        store.write("docs/d/tiles/1,0.png", b"not png").unwrap();
        let mut grid = TileGrid::new(PageSize { width: 128, height: 128 }, 64);
        assert_eq!(PagePersistence::load(&mut grid, &store, "d"), 1);
        assert_eq!(grid.get_pixel(0, 0), Some([7, 7, 7, 7]));
        assert_eq!(PagePersistence::load(&mut grid, &store, "../evil"), 0);
    }

    #[test]
    fn local_fs_store_round_trips_and_lists_recursively() {
        let root = std::env::temp_dir().join(format!("gpen-fs-{}", now_ms()));
        std::fs::create_dir_all(&root).unwrap();
        let mut store = LocalFsStore::new(&root);
        store.write("docs/a.png", &[1, 2]).unwrap();
        store.write("docs/nested/b.png", &[3]).unwrap();
        store.write("top.json", b"{}").unwrap();
        assert_eq!(store.read("docs/a.png"), Some(vec![1, 2]));
        let mut all = store.list("");
        all.sort();
        assert_eq!(all, vec!["docs/a.png", "docs/nested/b.png", "top.json"]);
        assert_eq!(store.list("docs").len(), 2);
        // atomic write leaves no temp sibling behind
        assert!(!root.join("docs/a.png.tmp").exists());
        store.remove("docs/a.png");
        assert_eq!(store.read("docs/a.png"), None);
        std::fs::remove_dir_all(&root).ok();
    }

    /// BUG-R3-03: a reopened page must start clean — otherwise every later
    /// save re-encodes the whole page from disk.
    #[test]
    fn load_clears_save_pending() {
        use super::persistence::PagePersistence;
        use sketchist_core::raster::{PageSize, TileGrid};
        let mut store = MemoryStore::new();
        let mut grid = TileGrid::new(PageSize { width: 64, height: 64 }, 64);
        grid.set_pixel(3, 3, 10, 10, 10, 255);
        let mut persist = PagePersistence::new("d9");
        persist.mark_dirty(&grid, &[TileGrid::tile_key(0, 0)]);
        assert!(persist.save_now(&mut store));
        let mut fresh = TileGrid::new(PageSize { width: 64, height: 64 }, 64);
        let n = PagePersistence::load(&mut fresh, &store, "d9");
        assert_eq!(n, 1);
        assert!(!fresh.has_dirty());
        assert!(!fresh.has_unsaved(), "reopened page starts clean");
    }

    /// BUG-R3-03: save_pending alone must block surface eviction.
    #[test]
    fn has_unsaved_covers_save_pending_only() {
        use sketchist_core::raster::{PageSize, TileGrid};
        let mut grid = TileGrid::new(PageSize { width: 64, height: 64 }, 64);
        grid.set_pixel(3, 3, 1, 2, 3, 255);
        grid.take_dirty();
        assert!(!grid.has_dirty());
        assert!(grid.has_unsaved(), "save_pending alone must block eviction");
    }
}
